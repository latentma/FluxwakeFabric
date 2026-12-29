import ClusterMemoryBus

extension SharedPages: PageRegion {}

extension SlabPool: StagingPool {
    public var slots: [any PageRegion] { pages }
    public func enqueue(slot: Int, matrix: any PageRegion, offset: Int, length: Int, sending: Bool) throws {
        guard let page = matrix as? SharedPages else { throw ComputeError.allocation }
        try enqueue(slot: slot, matrix: page, offset: offset, length: length, sending: sending)
    }
}
