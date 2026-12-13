import Testing
@testable import StorageCore

struct RegistryContinuityTests {
    private let disk = DiskID("disk43")!

    private func current(_ inventory: Inventory) async -> DiskNode? {
        var updates = await inventory.updates().makeAsyncIterator()
        return await updates.next()?.nodes[disk]
    }

    @Test func missingRegistryDoesNotHideReplacementOrReviveOldSelection() async throws {
        let inventory = Inventory(read: { _ in throw ReadError.unavailable })
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, whole: true))
        let original = try #require(await current(inventory))
        await inventory.receive(MediaEvent(kind: .changed, disk: disk, registryEntry: 43))
        let enriched = try #require(await current(inventory))
        #expect(enriched.id == original.id)
        #expect(enriched.id.registryEntry == 43)

        await inventory.receive(MediaEvent(kind: .changed, disk: disk, name: "Previous"))
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 45, whole: true))
        let replacement = try #require(await current(inventory))
        #expect(replacement.id != original.id)
        #expect(replacement.id.registryEntry == 45)
        #expect(replacement.name != "Previous")
    }

    @Test func partialChangeDoesNotLetLateRemovalRetireCurrentDisk() async throws {
        let inventory = Inventory(read: { _ in throw ReadError.unavailable })
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 45, whole: true))
        let live = try #require(await current(inventory))
        await inventory.receive(MediaEvent(kind: .changed, disk: disk, name: "Renamed"))
        await inventory.receive(MediaEvent(kind: .disappeared, disk: disk, registryEntry: 43))
        #expect(await current(inventory)?.id == live.id)
        await inventory.receive(MediaEvent(kind: .disappeared, disk: disk, registryEntry: 45))
        #expect(await current(inventory) == nil)
    }
}
