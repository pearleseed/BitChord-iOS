import BitChordCore
import Foundation
import Testing

@testable import Sources

/// Candidate ranking, queries, and duration swap guards for ``TrackMatcher``.
@Suite("Track Matcher Selection")
struct TrackMatcherSelectionTests {
    private func song(_ title: String, _ artist: String, _ duration: String? = nil) -> Song {
        Song(videoId: "x", title: title, artist: artist, durationText: duration)
    }

    @Test
    func picksTheClosestCandidateRatherThanTheFirstAcceptableOne() {
        let target = TrackMatcher.Target("Paniyon Sa", "Atif Aslam", durationSec: 247)
        let wrongLength = song("Paniyon Sa", "Atif Aslam", "4:32")
        let right = song("Paniyon Sa", "Atif Aslam, Tulsi Kumar", "4:06")
        #expect(TrackMatcher.best([wrongLength, right], target) == right)
    }

    @Test
    func usesTheAlbumToSeparateDuplicateJioSaavnRecordings() {
        let target = TrackMatcher.Target(
            "Brown Rang", "Yo Yo Honey Singh", durationSec: 175, album: "International Villager"
        )
        var wanted = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        wanted.albumName = "International Villager"
        var wrongButCloser = song("Brown Rang", "Yo Yo Honey Singh", "2:54")
        wrongButCloser.albumName = "Chaar Ikke"
        #expect(TrackMatcher.best([wrongButCloser, wanted], target) == wanted)
    }

    @Test
    func detectsConflictingReleasesWhenTheRequestedAlbumIsUnknown() {
        let target = TrackMatcher.Target("Brown Rang", "Yo Yo Honey Singh", durationSec: 175)
        var villager = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        villager.albumName = "International Villager"
        var chaarIkke = song("Brown Rang", "Yo Yo Honey Singh", "2:54")
        chaarIkke.albumName = "Chaar Ikke"
        var deluxe = villager
        deluxe.albumName = "International Villager (Deluxe Edition)"

        #expect(TrackMatcher.hasConflictingAlbums([villager, chaarIkke], target))
        #expect(!TrackMatcher.hasConflictingAlbums([villager, deluxe], target))
        var withAlbum = target
        withAlbum.album = "International Villager"
        #expect(!TrackMatcher.hasConflictingAlbums([villager, chaarIkke], withAlbum))
    }

    @Test
    func usesTheUniquelyFullestCreditToResolveAJioSaavnReleaseCollision() {
        let target = TrackMatcher.Target("Ek Dil Ek Jaan", "Shivam Pathak", durationSec: 220)
        var original = song("Ek Dil Ek Jaan", "Shivam Pathak, Mujtaba Aziz Naza, Kunal Pandit, Farhan Sabri", "3:40")
        original.albumName = "Padmaavat"
        var compilation = song("Ek Dil Ek Jaan", "Shivam Pathak", "3:39")
        compilation.albumName = "Top 20 - Romantic Songs 2018"
        var fromCompilation = song(
            "Ek Dil Ek Jaan (From Padmaavat)", "Shivam Pathak, Sanjay Leela Bhansali, A.M. Turaz", "3:39"
        )
        fromCompilation.albumName = "Bollywood Magic Mix"
        #expect(
            TrackMatcher.uniquelyMostCreditedCloseMatch([original, compilation, fromCompilation], target) == original)
    }

    @Test
    func retainsJioSaavnRefusalWhenConflictingReleasesTieOnCreditCoverage() {
        let target = TrackMatcher.Target("Mere Bina", "Pritam, Nikhil D'Souza", durationSec: 290)
        var first = song("Mere Bina", "Pritam, Nikhil D'Souza", "4:49")
        first.albumName = "Crook"
        var second = song("Mere Bina", "Pritam, Nikhil D'Souza", "4:51")
        second.albumName = "Sad Love Hits"
        #expect(TrackMatcher.uniquelyMostCreditedCloseMatch([first, second], target) == nil)
    }

    @Test
    func targetKeepsTheQueuedAlbumIdentity() {
        var queued = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        queued.albumName = "International Villager"
        queued.isExplicit = true
        let target = TrackMatcher.targetOf(queued)
        #expect(target.album == "International Villager")
        #expect(target.durationSec == 179)
        #expect(target.isExplicit == true)
    }

    @Test
    func explicitYouTubeTrackCannotMatchTheCensoredEdition() {
        let target = TrackMatcher.Target("Starboy", "The Weeknd", durationSec: 230, album: "Starboy", isExplicit: true)
        var clean = song("Starboy", "The Weeknd", "3:50")
        clean.albumName = "Starboy"
        clean.isExplicit = false
        var uncensored = clean
        uncensored.videoId = "uncensored"
        uncensored.isExplicit = true
        #expect(TrackMatcher.best([clean, uncensored], target) == uncensored)
        #expect(TrackMatcher.score(clean, target) == nil)
    }

    @Test
    func unknownYouTubeExplicitStateDoesNotRejectTheCreditedJioSaavnTrack() {
        let target = TrackMatcher.Target("For A Reason", "Karan Aujla, IKKY", durationSec: 180, isExplicit: nil)
        var wanted = song("For A Reason", "Karan Aujla, IKKY, Ikwinder Sahota, Milan D'Agostini", "3:00")
        wanted.videoId = "vLSaC03b"
        wanted.albumName = "P-POP CULTURE"
        wanted.isExplicit = true
        var remix = song("For A Reason", "Aye Manny", "3:00")
        remix.videoId = "sN24LH3L"
        remix.albumName = "For A Reason (Remix)"
        remix.isExplicit = false
        #expect(TrackMatcher.best([remix, wanted], target) == wanted)
        #expect(TrackMatcher.ranked([remix, wanted], target) == [wanted])
    }

    @Test
    func missingYouTubeBadgeDoesNotRejectExplicitIReallyDo() {
        let target = TrackMatcher.Target("I Really Do...", "Karan Aujla", durationSec: 193)
        var wanted = song("I Really Do...", "Karan Aujla, IKKY, Ikwinder Sahota, Jamal Europe", "3:13")
        wanted.videoId = "1vja2Ptl"
        wanted.isExplicit = true
        var other = song("I Really Do...", "Arjun Viraat, Shefali Alvares", "3:02")
        other.videoId = "WeCT149y"
        other.isExplicit = false
        #expect(TrackMatcher.best([other, wanted], target) == wanted)
    }

    @Test
    func unlabelledMusicVideoTimingCannotMakeAnotherArtistTheBrownRangMatch() {
        let target = TrackMatcher.Target("Brown Rang", "Yo Yo Honey Singh", durationSec: 211, isVideo: false)
        var wantedAudio = song("Brown Rang", "Yo Yo Honey Singh", "2:59")
        wantedAudio.videoId = "vj2tW1iy"
        wantedAudio.albumName = "International Villager"
        var wrongExactRuntime = song("Brown Rang", "Lovely, Jais Rikhi, Love Sagar", "3:30")
        wrongExactRuntime.videoId = "UgOpg53G"
        wrongExactRuntime.albumName = "Brown Rang"
        #expect(TrackMatcher.best([wrongExactRuntime, wantedAudio], target) == wantedAudio)
        #expect(TrackMatcher.ranked([wrongExactRuntime, wantedAudio], target) == [wantedAudio])
        #expect(!TrackMatcher.hasConflictingAlbums([wantedAudio], target))
    }

    @Test
    func manualVideoAudioSwitchAcceptsTheOfficialSongDespiteALongVisualIntro() {
        let target = TrackMatcher.Target("Big Dawgs", "Hanumankind, Kalmi", durationSec: 391, isVideo: true)
        var officialAudio = song("Big Dawgs", "Hanumankind, Kalmi", "3:11")
        officialAudio.videoId = "official-audio"
        var cover = song("Big Dawgs", "Unrelated Cover Artist", "6:31")
        cover.videoId = "cover"
        #expect(TrackMatcher.best([officialAudio, cover], target) == nil)
        #expect(TrackMatcher.bestOfficialAudioForVideo([cover, officialAudio], target) == officialAudio)
    }

    @Test
    func hasNothingToOfferWhenNoCandidateIsTheRecording() {
        let target = TrackMatcher.Target("Paniyon Sa", "Atif Aslam")
        #expect(TrackMatcher.best([song("Paniyon Sa", "Some Cover Band")], target) == nil)
        #expect(TrackMatcher.best([], target) == nil)
    }

    @Test
    func queriesNormaliseTitlesAndRejectEmptyTitle() {
        let queries = TrackMatcher.queries(
            TrackMatcher.Target("Paniyon Sa (From \"Satyameva Jayate\") | Official Video", "Atif Aslam, Tulsi Kumar")
        )
        #expect(queries == ["paniyon sa atif aslam", "paniyon sa"])
        #expect(
            TrackMatcher.queries(TrackMatcher.Target("Shape of You (Acoustic)", "")) == ["shape of you acoustic"]
        )
        #expect(TrackMatcher.queries(TrackMatcher.Target("", "Atif Aslam")).isEmpty)
    }

    @Test
    func onlySwapsInACopyOfDemonstrablyTheSameLength() {
        let playing = TrackMatcher.Target("Jo Tere Sang", "Jeet Gannguli", durationSec: 306)
        #expect(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:06"), playing, 2))
        #expect(TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:04"), playing, 2))
        #expect(!TrackMatcher.withinSeconds(song("Jo Tere Sang", "x", "5:12"), playing, 2))
        #expect(!TrackMatcher.withinSeconds(song("Jo Tere Sang", "x"), playing, 2))
        #expect(
            !TrackMatcher.withinSeconds(
                song("Jo Tere Sang", "x", "5:06"), TrackMatcher.Target("Jo Tere Sang", "Jeet Gannguli"), 2
            )
        )
    }

    private static let runtimeCases: [(raw: String?, expected: Int?)] = [
        ("3:45", 225),
        ("1:02:03", 3_723),
        (nil, nil),
        ("live", nil),
        ("0:00", nil)
    ]

    @Test(arguments: runtimeCases)
    func readsARuntimeOffAQueueRow(testCase: (raw: String?, expected: Int?)) {
        #expect(TrackMatcher.secondsOf(testCase.raw) == testCase.expected)
    }

    struct MismatchCase: Sendable {
        let expectedSec: Int?
        let actualSec: Int?
        let isMismatch: Bool
    }

    @Test(arguments: [
        MismatchCase(expectedSec: 302, actualSec: 209, isMismatch: true),
        MismatchCase(expectedSec: 302, actualSec: 296, isMismatch: false),
        MismatchCase(expectedSec: 302, actualSec: 288, isMismatch: false),
        MismatchCase(expectedSec: nil, actualSec: 209, isMismatch: false),
        MismatchCase(expectedSec: 302, actualSec: nil, isMismatch: false)
    ])
    func severeDurationMismatchIsDetectedOnlyPastTheLimit(_ testCase: MismatchCase) {
        #expect(
            TrackMatcher.isSevereMismatch(expectedSec: testCase.expectedSec, actualSec: testCase.actualSec)
                == testCase.isMismatch
        )
    }

    @Test
    func saoPauloRegressionMatchesAgainstTheCatalogueRuntime() {
        let catalogue = TrackMatcher.Target("Sao Paulo", "The Weeknd, Anitta", durationSec: 302)
        let youtubeVideoRuntime = 209
        #expect(TrackMatcher.isSevereMismatch(expectedSec: catalogue.durationSec, actualSec: youtubeVideoRuntime))
        let jioSaavnCandidate = 302
        #expect(!SourceResolver.sameRecordingAs(jioSaavnCandidate, youtubeVideoRuntime))
        #expect(SourceResolver.sameRecordingAs(jioSaavnCandidate, catalogue.durationSec))
        #expect(TrackMatcher.withinSeconds(song("Sao Paulo", "The Weeknd, Anitta", "5:02"), catalogue, 2))
    }
}
