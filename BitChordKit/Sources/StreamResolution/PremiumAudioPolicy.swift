/// YouTube's higher AAC tier is nominally 256 kbps. The actual rate in the
/// signed-in player response must also fit the current network budget.
enum PremiumAudioPolicy {
    static func shouldRequest(optedIn: Bool, signedIn: Bool, canDecode: Bool, ceilingKbps: Int) -> Bool {
        optedIn && signedIn && canDecode && ceilingKbps >= 256
    }
}

extension PlayerResponse.Format {
    /// WebM Opus (774) is not playable through this app's AVPlayer path.
    /// Only the AAC-LC in MP4 rendition (141) is eligible for playback.
    var isPremium: Bool { itag == 141 || itag == 774 }

    var isPlayablePremiumAAC: Bool {
        guard itag == 141, isMP4Audio, let mimeType else { return false }
        return mimeType.contains(#"codecs="mp4a.40.2""#)
    }
}
