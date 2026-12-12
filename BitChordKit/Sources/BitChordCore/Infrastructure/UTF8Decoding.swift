extension String {
    /// Preserves readable text around malformed sequences in metadata and truncated byte ranges.
    /// Use a failable initializer when the caller must reject an invalid payload.
    public init(repairingUTF8 bytes: some Collection<UInt8>) {
        self.init(decoding: bytes, as: UTF8.self)
    }
}
