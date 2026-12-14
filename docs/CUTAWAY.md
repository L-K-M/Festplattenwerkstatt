# Design note: the cutaway disk map

Festplattenwerkstatt's objects are physical devices, partitions at exact byte offsets, APFS containers that are disks living inside a partition, volumes that share one pool of free space, and disk images. The app's own plan opens with its defining worry: someone with two identical drives must identify the right one and see exactly what an operation will change. Three concepts follow, then the one this branch builds.

## 1. Schnittzeichnung — the cutaway

**Inspiration.** Nesting and proportion are the hardest truths in Disk Utility to read, and the interesting partitions are slivers. On this Mac, a 16.8 MB Microsoft Reserved partition is 0.0008% of a 2 TB drive: 0.006 pt wide in the old strip, which hid labels under 44 pt.

**Before.** The inspector opens on a true-scale slab of the device: anodised blocks with a lit chamfer and a darker front edge, 1 pt kerfs, hatching where nothing is allocated, and a machinist's scale above.

**During.** A loupe travels with the pointer: blocks within 56 pt open to 72 pt, falling off smoothly by 132 pt, and the large neighbour gives up the room. The scale warps with the slab and grows finer marks where it is magnified, each fading in by the size of its round step, so nothing pops. Crossing into another block gives a Force Touch detent. A readout line names the block and its enlargement: “Microsoft reserved partition — Microsoft Reserved · 16.8 MB at 17 KB · drawn 14,000× larger”. Clicking a partition lifts it 3 pt and unfolds its contents below through a detail callout, two lines converging to a full-width tray in 0.42 s. Volumes drop in 45 ms apart; free space is the open floor, and dimension lines under it show how far a volume's quota lets it grow.

**You have to see this.** A sliver opening into a labelled block as megabyte marks sprout above it; a 5 GB partition's contents growing out of its tiny block to fill the window.

**After.** An operation's preview redraws the map at true scale with the loupe off and hatches what will change: the volume to unmount or rename, the container to verify, the image to eject.

**Everyday.** True scale is the resting state. A selected sliver stays open. In a row too crowded for every sliver nearby to open, the loupe narrows so the one under the pointer still does, and large blocks keep half their width. Arrow keys walk blocks, Return opens, Escape closes; selection is shared with the sidebar; every block is a VoiceOver element; the exact table stays below.

## 2. Kennzeichen — number plates for drives

**Inspiration.** Two identical USB sticks, and identity facts the app already reads: media UUID, serial, model, USB location.

**Before.** Each physical device gets a stable plate: four Crockford Base32 characters plus a two-colour band and stripe pattern, derived only from immutable facts, never from the reusable diskN name or the port. If two visible drives collide, both expand to six characters. The plate appears on the sidebar row, window title, inspector, Activity rows, operation preview and final button (“Eject ESD-USB · K7QM”). USB location is shown separately as a volatile fact.

**During.** Plugging a drive in inserts its row in 300 ms with the plate already attached. A lookalike (same model and size) opens a two-column comparison with the differing facts first; if no verified fact differs, destructive commands stay unavailable and say why. Unplugging leaves a ghost row, “Removed at 14:02”, until something else is selected.

**After.** File → Print Drive Labels prints stickers with plate, name and capacity for the physical sticks.

**You have to see this.** Two identical sticks arrive wearing different plates, and the printer produces matching stickers.

**Everyday.** Plates are 16 pt, static and readable by VoiceOver. A plate is a mnemonic, not proof: previews still list serial suffix, media UUID and affected volumes. A drive without identifying facts gets an explanation, never a fake plate.

## 3. Der Rohling — sizing a blank by hand

**Inspiration.** The plan's second key workflow, a 50 GB sparse image whose size must survive every edit, and the recorded fact that such an image begins as a 16,777,216-byte file.

**Before.** New Disk Image shows one object: a translucent cartridge whose height is the logical size on a log scale from 128 MB to 4 TB, beside a gauge of free space on the destination volume. The size field keeps focus.

**During.** Drag the cartridge lip to size it, with detents at the existing presets (700 MB; 1, 8, 10, 25, 50 and 100 GB), a 4 pt magnetic zone and haptic ticks; Option-drag disables snapping, and ↑/↓ in the field step between detents. Typing “50 GB” animates the cartridge to the same height. An ASIF is glass with a sliver at the bottom: “50 GB of room, about 16.8 MB of file on this macOS build”. Switching to Raw fills it solid in 400 ms and the destination gauge drops by 50 GB; if it will not fit, the overflow hangs over the gauge in red hatching with “Needs 50 GB, 38 GB free”. Encryption closes a hatched lid.

**After.** Save seals the lid with a click and the cartridge drops into Disk Images in the sidebar; Inspect Image redraws the glass with measured logical, file and allocated bytes.

**You have to see this.** Flipping Sparse and Raw and watching 50 GB solidify while the destination gauge lurches.

**Everyday.** The exact byte field stays primary, dragging is optional, and Reduce Motion replaces the animation with crossfades.

## The commitment: Schnittzeichnung

The cutaway is the workspace people see on every visit, not a moment in an occasional flow. It explains the hardest concept in the domain (what lives inside what, and who shares which free space) with the app's own data, and it makes the existing promise of exact offsets visible instead of tabular. It needs only read-only discovery, so it runs with real disks in any build; image creation, by contrast, is gated behind a signed and qualified build. Its ten-second demonstration is self-explanatory: sweep the pointer, a sliver opens, the readout says by how much; click, and a partition's contents unfold out of it. Its vocabulary comes from the name: a Werkstatt has technical drawings, section hatching, detail callouts, calipers and anodised parts, and each of those carries information here rather than decoration.

Three helper models critiqued the concepts. Two chose the cutaway; the third preferred the plates for everyday safety and argued that any magnification is a spatial lie near destructive work. That critique shaped the build: true scale is the resting state, the magnification factor is always printed, selected slivers stay open so they can be clicked without chasing them, and the loupe is documented as an inspection aid that operation previews must not use.

## What I deliberately did not do

- No magnification in previews of changes. Unmount, verify, eject and rename previews draw true scale with the affected parts hatched, outlined and listed; erase and partition will do the same once they exist.
- No fake progress. Verify gets no scanning beam, because the checker reports no progress.
- No photographs of drives, 3D or custom window chrome. The materials stay inside the map; the window, sidebar, toolbar and table remain native.
- No sound on hover or keyboard navigation. A click in the map makes one sound for what it did: a tick, or the fold and unfold of a detail. Sounds follow the system's interface-sound setting and can be turned off in Settings.
- No changes to storage operations or capability rules, and no new data reads: the map draws what the inventory already observed and omits a breakdown that does not add up.
- No reserve hatching inside a volume's block. APFS already counts an unfilled reserve as used, so the block spans it and a dimension line marks it.

## Kennzeichen, as built

Every physical drive wears its plate in the sidebar row, the window subtitle (“disk4 · K7QM”), the inspector header and the Actions popover. A drive's plate stays the same in any port and whatever diskN name macOS gives it.

- **Where a plate comes from.** The app reads the drive's own serial number from the I/O Registry, or else the serial number of the first USB device above it; a hub farther up is shared and never counts. It keeps the model name, a SHA-256 digest of the source, model and serial number, and the serial number's last four characters, never the serial number itself. A serial number that is too short, one repeated character, an ascending run (123456789, or 1234567890 in keyboard order) or a word such as “Not Available” gives no plate, whatever spaces or dashes it contains, and the Identity section says why.
- **Collisions.** Two visible drives whose four-character codes match both grow to six characters, and to eight if needed. Two drives that report the same model and serial number get no plate at all; each names the other.
- **The band.** One light and one dark colour from eight, in one of four patterns (split, diagonal, bars, chevron), so the pattern shows even in grey; the code is what tells two drives apart. Yellow never pairs with black, which would read as a hazard stripe. The face is white in both appearances, as on the printed label.
- **Lookalikes.** A drive with the same reported model name and capacity as another connected drive gets a comparison in its Identity section: facts that identify the hardware (plate, serial number suffix, USB location) before facts about what is on it today (partitions and volumes, partition map UUID, capacity), differing facts first. If nothing verified differs, the Identity section and the Actions popover say to unplug one before changing either.
- **Arrival and removal.** A new drive's row fades and slides in over 0.3 s, fading only with Reduce Motion. When the selected drive is unplugged, its row stays in the sidebar, dimmed and marked “Removed at 14:02”, until something else is selected or the drive comes back, which selects it again. Only a drive that had a plate can come back this way, so a twin reporting the same serial number never stands in for it.
- **Labels.** File → Print Drive Labels (⌘P) prints a 3.5 × 1.25 inch sticker for each plated drive, two across at true size on Letter or A4: plate, name, capacity and the serial number's last four characters.

Not built: Activity rows, operation previews and confirmation buttons do not show plates yet. Every job the app can run today targets a disk image, and images have no plate. The physical device commands that would use them are still unavailable, so the lookalike warning advises rather than gates.

## Der Rohling, as built

New Disk Image opens on the blank beside the form. Its height is the logical size on a log scale from 128 MB to 4 TB, marked at each decade, with a notch at every size the lip snaps to. The size field has focus and stays the primary control; its caption keeps four lines' room, so the blank never moves under the pointer.

- **Sizing.** Drag anywhere along the blank to move its lip. Within 4 pt of a detent (700 MB; 1, 8, 10, 25, 50, 100, 250 and 500 GB; 1 and 2 TB) it snaps there, with a Force Touch tick. When the size is in MiB or GiB, typed or picked, the detents are the same numbers of MiB and GiB (1 and 2 TB become 1024 and 2048 GiB), so snapping and stepping never switch unit families; Option-drag sizes freely, rounded to three significant figures (whole MiB, half GiB or whole GiB in binary units). ↑ and ↓ in the size field step between the same sizes and the ends of the range, rounded inside it in the units the size is in, and VoiceOver's adjust actions do the same; VoiceOver reads the size with “Encrypted” and “Saved” when the lid and seal show them. Typing a size moves the blank as soon as it parses. ExFAT and MS-DOS stop at 256 MB and 50 GB, with the slot above 50 GB hatched out. Sizes past 4 TB pin the lip to the top with an arrow.
- **Glass and solid.** An ASIF is glass with a sliver at the bottom for the file it starts as. The caption gives that file's size only where it was measured: on 26A434 a new 50 GB APFS ASIF is a 16,777,216-byte file, which the app confirmed again while this was built, or 16,793,600 bytes when encrypted, measured twice. Elsewhere it says the file starts small. Switching to Raw fills the blank solid in 0.4 s, because a raw image's file is as long as the image from the start.
- **Destination.** A bar shows the volume of the last used folder, or the home folder before anything has been saved, with what is in use and the most the new image takes once full. The Create preview draws the same bar for the folder chosen in the Save panel. Anything that does not fit hangs past the end in red hatching: “Needs up to 50 GB, 38 GB available”.
- **Encryption and saving.** Turning on encryption slides a hatched lid onto the blank. When the image is saved, a lid closes with a sealed band and one click, following the sound settings. Inspect Image draws the file as measured: the outline is the logical size, the glass the file length and the solid part the space on disk, each keyed to its row.
- **Reduce Motion.** The fill and the lid cross-fade instead of moving, and the size changes without animation.

Two parts of the concept were dropped because they would have been untrue or impossible. The destination bar does not lurch when switching to Raw: APFS stores a raw image's unused blocks sparsely (a 256 MB raw copy here took 1,589,248 bytes), so both formats start small on disk and can grow to their full logical size. And the blank does not drop into Disk Images, because creating an image does not attach it.
