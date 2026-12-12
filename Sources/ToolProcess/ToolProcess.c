#include "ToolProcess.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/disk.h>
#include <sys/mount.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int64_t now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static int make_pipe(int p[2]) {
    if (pipe(p) == -1) return errno;
    if (fcntl(p[0], F_SETFL, O_NONBLOCK) == -1) return errno;
    return 0;
}

static bool drain(int fd, uint8_t *retained, size_t limit, FPWOutput *output) {
    uint8_t chunk[8192];
    // Bound work per ready descriptor so a flood cannot starve the other pipe or deadline.
    for (int i = 0; i < 16; i++) {
        ssize_t size = read(fd, chunk, sizeof(chunk));
        if (size == 0) return false;
        if (size < 0) return errno == EAGAIN || errno == EINTR;
        size_t kept = (size_t)size < limit - output->count ? (size_t)size : limit - output->count;
        memcpy(retained + output->count, chunk, kept);
        output->count += kept;
        output->discarded += (size_t)size - kept;
    }
    return true;
}

FPWToolResult fpw_run_tool(const char *const *argv, int deadline_ms, bool interruptible,
                          int inherited_fd, int child_fd, int lease_fd, const uint8_t *input, size_t input_size,
                          uint8_t *out, size_t out_limit, uint8_t *err, size_t err_limit) {
    FPWToolResult result = {.exit_code = -1};
    int stdout_pipe[2] = {-1, -1}, stderr_pipe[2] = {-1, -1};
    int input_pipe[2] = {-1, -1};
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attrs;
    pid_t pid = -1;
    char *environment[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C", NULL};

    // The entire private input fits in one pipe write before spawn.
    // Close the writer first so the child sees EOF even on an early exit.
    if (input_size) {
        if (!input || input_size > 255) { result.error = EINVAL; goto close_pipes; }
        if (pipe(input_pipe) != 0) { result.error = errno; goto close_pipes; }
        if (input_pipe[0] <= STDERR_FILENO || input_pipe[1] <= STDERR_FILENO ||
            fcntl(input_pipe[0], F_SETFD, FD_CLOEXEC) == -1 ||
            fcntl(input_pipe[1], F_SETFD, FD_CLOEXEC) == -1 ||
            write(input_pipe[1], input, input_size) != (ssize_t)input_size) {
            result.error = EIO;
            goto close_pipes;
        }
        close(input_pipe[1]);
        input_pipe[1] = -1;
    }
    if ((result.error = make_pipe(stdout_pipe)) || (result.error = make_pipe(stderr_pipe))) goto close_pipes;
    if ((result.error = posix_spawn_file_actions_init(&actions))) goto close_pipes;
    if ((result.error = posix_spawnattr_init(&attrs))) goto destroy_actions;
    if ((result.error = input_size
            ? posix_spawn_file_actions_adddup2(&actions, input_pipe[0], STDIN_FILENO)
            : posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)) ||
        (result.error = posix_spawn_file_actions_adddup2(&actions, stdout_pipe[1], STDOUT_FILENO)) ||
        (result.error = posix_spawn_file_actions_adddup2(&actions, stderr_pipe[1], STDERR_FILENO)) ||
        (result.error = posix_spawn_file_actions_addchdir(&actions, "/")) ||
        (result.error = posix_spawnattr_setpgroup(&attrs, 0)) ||
        (result.error = posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))) {
        goto destroy_attrs;
    }
    // Duplicate the lease before installing the tool's image alias. Never
    // overwrite a source descriptor that is still needed by a file action.
    if (lease_fd >= 0) {
        int slot = 60;
        while (slot == inherited_fd || slot == child_fd || slot == lease_fd) slot++;
        if ((result.error = posix_spawn_file_actions_adddup2(&actions, lease_fd, slot))) goto destroy_attrs;
    }
    if (inherited_fd >= 0 &&
        (result.error = posix_spawn_file_actions_adddup2(&actions, inherited_fd, child_fd))) {
        goto destroy_attrs;
    }
    result.error = posix_spawn(&pid, argv[0], &actions, &attrs, (char *const *)argv, environment);
destroy_attrs:
    posix_spawnattr_destroy(&attrs);
destroy_actions:
    posix_spawn_file_actions_destroy(&actions);
close_pipes:
    if (input_pipe[0] != -1) close(input_pipe[0]);
    if (input_pipe[1] != -1) close(input_pipe[1]);
    if (stdout_pipe[1] != -1) close(stdout_pipe[1]);
    if (stderr_pipe[1] != -1) close(stderr_pipe[1]);
    if (result.error) goto finish;

    result.pid = pid;
    bool exited = false;
    struct pollfd fds[] = {{stdout_pipe[0], POLLIN, 0}, {stderr_pipe[0], POLLIN, 0}};
    int64_t deadline = now_ms() + deadline_ms;
    int64_t drain_until = INT64_MAX;
    for (;;) {
        if (!exited) {
            siginfo_t info = {0};
            int waited = waitid(P_PID, (id_t)pid, &info, WEXITED | WNOHANG | WNOWAIT);
            if (waited == 0 && info.si_pid == pid) {
                // Keep the child waitable until we finish draining so its PID
                // cannot be reused if we need to stop inherited writers.
                exited = true;
                drain_until = now_ms() + 250;
            } else if (waited < 0 && errno != EINTR) {
                result.error = errno;
                break;
            }
        }
        if (exited && fds[0].fd == -1 && fds[1].fd == -1) break;
        int64_t current = now_ms();
        if (exited && current >= drain_until) {
            result.incomplete_output = true;
            if (interruptible) kill(-pid, SIGKILL);
            break;
        }
        if (!exited && !result.timed_out && current >= deadline) {
            result.timed_out = true;
            // Read-only tools can be stopped as a group. Writes retain the worker
            // and reservations until exit because termination is not a rollback.
            if (interruptible) kill(-pid, SIGKILL);
        }
        if (poll(fds, 2, 25) < 0 && errno != EINTR) {
            result.error = errno;
            break;
        }
        if (fds[0].revents && !drain(fds[0].fd, out, out_limit, &result.out)) fds[0].fd = -1;
        if (fds[1].revents && !drain(fds[1].fd, err, err_limit, &result.err)) fds[1].fd = -1;
    }
    if (exited) {
        int status = 0;
        pid_t waited;
        do { waited = waitpid(pid, &status, 0); } while (waited < 0 && errno == EINTR);
        if (waited == pid) {
            if (WIFEXITED(status)) result.exit_code = WEXITSTATUS(status);
            if (WIFSIGNALED(status)) result.signal = WTERMSIG(status);
        } else {
            result.error = errno;
        }
    }
finish:
    if (stdout_pipe[0] != -1) close(stdout_pipe[0]);
    if (stderr_pipe[0] != -1) close(stderr_pipe[0]);
    return result;
}

// Only called with a checked, open whole-image block device. The kernel
// refuses ejection when another device node on this anchor is still open.
int fpw_eject_readonly_image(int fd, uint64_t logical_bytes) {
    struct stat st;
    uint32_t writable, block_size;
    uint64_t blocks;
    if (fstat(fd, &st) != 0) return errno;
    if (!S_ISBLK(st.st_mode)) return ENODEV;
    if (ioctl(fd, DKIOCISWRITABLE, &writable) ||
        ioctl(fd, DKIOCGETBLOCKSIZE, &block_size) ||
        ioctl(fd, DKIOCGETBLOCKCOUNT, &blocks)) return errno;
    if (writable || !block_size || !blocks || logical_bytes % block_size ||
        logical_bytes / block_size != blocks) return ENODEV;
    return ioctl(fd, DKIOCEJECT) == 0 ? 0 : errno;
}

// The APFS mount is held across scope checks. Do not fall back to a path,
// a device name, or a second write if the observed label disagrees.
int fpw_check_image_mount(int fd, const char *mount, const char *device) {
    struct statfs fs;
    if (!mount || !device) return EINVAL;
    if (fstatfs(fd, &fs) != 0) return errno;
    if (getuid() == 0 || getuid() != geteuid() || fs.f_owner != getuid() ||
        strcmp(fs.f_mntfromname, device) || strcmp(fs.f_mntonname, mount) ||
        strcmp(fs.f_fstypename, "apfs") || (fs.f_flags & (MNT_ROOTFS | MNT_RDONLY)) ||
        !(fs.f_flags & MNT_LOCAL) || (fs.f_flags & MNT_DONTBROWSE)) return ENODEV;
    return 0;
}

int fpw_rename_image_volume(int fd, const char *mount, const char *device, const char *old_name, const char *name) {
    if (!name || !old_name || !*name || strlen(name) > 255) return EINVAL;
    int error = fpw_check_image_mount(fd, mount, device);
    if (error) return error;
    struct attrlist fields = {.bitmapcount = ATTR_BIT_MAP_COUNT, .volattr = ATTR_VOL_INFO | ATTR_VOL_NAME};
    struct { uint32_t size; attrreference_t ref; char text[MAXPATHLEN]; } prior = {0};
    if (fgetattrlist(fd, &fields, &prior, sizeof(prior), 0) != 0) return errno;
    if (prior.ref.attr_dataoffset != sizeof(prior.ref) ||
        prior.ref.attr_length > sizeof(prior.text) || prior.ref.attr_length != strlen(old_name) + 1 ||
        prior.size < offsetof(typeof(prior), text) + prior.ref.attr_length ||
        memcmp(prior.text, old_name, prior.ref.attr_length)) return ESTALE;
    // Darwin expects room for a full name and a reference including the NUL.
    struct { attrreference_t ref; char text[MAXPATHLEN]; } data = {0};
    data.ref.attr_dataoffset = sizeof(data.ref);
    data.ref.attr_length = (uint32_t)strlen(name) + 1;
    memcpy(data.text, name, data.ref.attr_length);
    return fsetattrlist(fd, &fields, &data, sizeof(data), 0) == 0 ? 0 : errno;
}
