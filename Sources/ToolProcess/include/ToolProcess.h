#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

typedef struct {
    size_t count;
    uint64_t discarded;
} FPWOutput;

typedef struct {
    int error;
    int exit_code;
    int signal;
    int pid;
    bool timed_out;
    bool incomplete_output;
    FPWOutput out;
    FPWOutput err;
} FPWToolResult;

FPWToolResult fpw_run_tool(const char *const *argv, int deadline_ms, bool interruptible,
                          int inherited_fd, int child_fd, int lease_fd, const uint8_t *input, size_t input_size,
                          uint8_t *out, size_t out_limit, uint8_t *err, size_t err_limit);

int fpw_eject_readonly_image(int fd, uint64_t logical_bytes);
int fpw_check_image_mount(int fd, const char *mount, const char *device);
int fpw_rename_image_volume(int fd, const char *mount, const char *device, const char *old_name, const char *name);
