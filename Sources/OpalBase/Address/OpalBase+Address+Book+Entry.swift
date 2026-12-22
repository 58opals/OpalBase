// OpalBase+Address+Book+Entry.swift

import Foundation

extension _OpalBase.Address.Book {
    package struct Entry {
        package let address: OpalBase.Address
        package let derivationPath: OpalBase.Key.DerivationPath
        let createdAt: Date
        package var isUsed: Bool
        package var isReserved: Bool
        var cache: Cache
        
        package init(address: OpalBase.Address,
             derivationPath: OpalBase.Key.DerivationPath,
             createdAt: Date = .init(),
             isUsed: Bool,
             isReserved: Bool,
             cache: Cache = .init()) {
            self.address = address
            self.derivationPath = derivationPath
            self.createdAt = createdAt
            self.isUsed = isUsed
            self.isReserved = isReserved
            self.cache = cache
        }
    }
}

// MARK: - Initialize
extension _OpalBase.Address.Book {
    func initializeEntries() async throws {
        for usage in OpalBase.Key.DerivationPath.Usage.allCases {
            try await generateEntries(for: usage,
                                      entryCount: gapLimit,
                                      isUsed: false)
        }
    }
}

// MARK: - Generate
extension _OpalBase.Address.Book {
    package func generateEntriesIfNeeded(for usage: OpalBase.Key.DerivationPath.Usage) async throws {
        let numberOfRemainingUnusedEntries = inventory.listEntries(for: usage)
            .reversed()
            .prefix { !$0.isUsed }
            .count
        guard numberOfRemainingUnusedEntries < gapLimit else { return }
        
        let numberOfMissingEntries = gapLimit - numberOfRemainingUnusedEntries
        guard numberOfMissingEntries > 0 else { return }
        
        try await generateEntries(for: usage,
                                  entryCount: numberOfMissingEntries,
                                  isUsed: false)
    }
    
    package func generateEntries(for usage: OpalBase.Key.DerivationPath.Usage,
                         entryCount: Int,
                         isUsed: Bool,
                         shouldNotifyNewEntries: Bool = true) async throws {
        let newEntries = try makeEntries(
            for: usage,
            entryCount: entryCount,
            isUsed: isUsed,
            in: inventory
        )
        // Commit the whole derived batch before publishing can reenter the book.
        for newEntry in newEntries {
            inventory.append(newEntry, usage: usage)
        }
        if shouldNotifyNewEntries {
            for newEntry in newEntries {
                await notifyNewEntry(newEntry)
            }
        }
    }

    func generateEntriesForRestoration(
        for usage: OpalBase.Key.DerivationPath.Usage,
        entryCount: Int,
        isUsed: Bool
    ) throws {
        let newEntries = try makeEntries(
            for: usage,
            entryCount: entryCount,
            isUsed: isUsed,
            in: inventory
        )
        for newEntry in newEntries {
            inventory.append(newEntry, usage: usage)
        }
    }

    func makeEntries(
        for usage: OpalBase.Key.DerivationPath.Usage,
        entryCount: Int,
        isUsed: Bool,
        in inventory: Inventory
    ) throws -> [Entry] {
        guard entryCount > 0 else { return [] }

        let currentCount = inventory.countEntries(for: usage)
        let (desiredCount, didOverflow) = currentCount.addingReportingOverflow(entryCount)
        guard !didOverflow else { throw Error.indexOutOfBounds }

        var indices: [UInt32] = .init()
        indices.reserveCapacity(entryCount)
        for indexValue in currentCount ..< desiredCount {
            guard let index = UInt32(exactly: indexValue) else { throw Error.indexOutOfBounds }
            indices.append(index)
        }

        if let cachedUsageDerivation = usageDerivationCache[usage] {
            return try makeEntriesUsingUsageDerivationCache(
                usage: usage,
                indices: indices,
                cachedUsageDerivation: cachedUsageDerivation,
                isUsed: isUsed
            )
        }
        return try indices.map { index in
            try makeEntry(
                for: usage,
                index: index,
                isUsed: isUsed
            )
        }
    }
    
    private func makeEntry(for usage: OpalBase.Key.DerivationPath.Usage,
                           index: UInt32,
                           isUsed: Bool) throws -> Entry {
        let address = try generateAddress(at: index, for: usage)
        let derivationPath = try createDerivationPath(usage: usage, index: index)
        
        if let existingEntry = inventory.findEntry(for: address) { throw Error.entryDuplicated(existingEntry) }
        
        return Entry(address: address,
                     derivationPath: derivationPath,
                     isUsed: isUsed,
                     isReserved: false)
    }
    
    private func makeEntriesUsingUsageDerivationCache(
        usage: OpalBase.Key.DerivationPath.Usage,
        indices: [UInt32],
        cachedUsageDerivation: UsageDerivationCache,
        isUsed: Bool
    ) throws -> [Entry] {
        var entries: [Entry] = .init()
        entries.reserveCapacity(indices.count)
        
        for index in indices {
            let derivationPath = try createDerivationPath(usage: usage, index: index)
            let childExtendedPrivateKey = try cachedUsageDerivation.baseExtendedPrivateKey.derived(indices: [index])
            let compressedPublicKey = childExtendedPrivateKey.publicKey.publicKey.rawRepresentation
            let address = try makeAddress(fromCompressedPublicKey: compressedPublicKey)
            if let existingEntry = inventory.findEntry(for: address) { throw Error.entryDuplicated(existingEntry) }
            
            entries.append(Entry(address: address,
                                 derivationPath: derivationPath,
                                 isUsed: isUsed,
                                 isReserved: false))
        }
        
        return entries
    }
}

// MARK: - Get
extension _OpalBase.Address.Book {
    func selectNextEntry(for usage: OpalBase.Key.DerivationPath.Usage) async throws -> Entry {
        try await generateEntriesIfNeeded(for: usage)
        
        let entries = inventory.listEntries(for: usage)
        guard let nextEntry = entries.first(where: { !$0.isUsed && !$0.isReserved }) else { throw Error.entryNotFound }
        
        return nextEntry
    }
    
    package func reserveNextEntry(for usage: OpalBase.Key.DerivationPath.Usage) async throws -> Entry {
        let nextEntry = try await selectNextEntry(for: usage)
        return try await reserveEntryMaintainingGap(nextEntry)
    }

    func reserveEntryMaintainingGap(_ candidateEntry: Entry) async throws -> Entry {
        let reservedEntry = try reserveEntry(address: candidateEntry.address)
        do {
            try await generateEntriesIfNeeded(for: reservedEntry.derivationPath.usage)
            return reservedEntry
        } catch {
            _ = try? releaseReservation(address: reservedEntry.address,
                                        shouldKeepUsed: candidateEntry.isUsed)
            throw error
        }
    }
}

// MARK: - Mark
extension _OpalBase.Address.Book {
    func isAddressUsed(_ address: OpalBase.Address) throws -> Bool {
        guard let entry = inventory.findEntry(for: address) else { throw Error.addressNotFound }
        return entry.isUsed
    }
    
    func mark(address: OpalBase.Address, isUsed: Bool) async throws {
        let entry = try inventory.mark(address: address, isUsed: isUsed)
        try await generateEntriesIfNeeded(for: entry.derivationPath.usage)
    }
}

extension _OpalBase.Address.Book.Entry: Sendable {}
extension _OpalBase.Address.Book.Entry: Hashable {}
extension _OpalBase.Address.Book.Entry: Equatable {}
