import BitChordCore
import Foundation
import Testing

@testable import Sources

/// Cross-source matching rules for titles, artists, takes, and runtimes.
@Suite("Track Matcher")
struct TrackMatcherTests {
    private func song(_ title: String, _ artist: String, _ duration: String? = nil) -> Song {
        Song(videoId: "x", title: title, artist: artist, durationText: duration)
    }

    private func matches(_ candidate: Song, _ title: String, _ artist: String, _ durationSec: Int? = nil) -> Bool {
        TrackMatcher.matches(candidate, title: title, artist: artist, durationSec: durationSec)
    }

    @Test(arguments: [
        ("Bohemian Rhapsody (Remastered 2011)", "Queen", "Bohemian Rhapsody", "Queen"),
        ("Sunflower", "Post Malone, Swae Lee", "Sunflower (feat. Swae Lee)", "Post Malone"),
        // Punctuation and case are not identity.
        ("Don't Stop Me Now", "QUEEN", "Dont Stop Me Now", "Queen"),
        ("Jack & Jill", "Nursery", "Jack and Jill", "Nursery")
    ])
    func matchesSameRecordingAcrossDifferingCatalogueTitles(
        candidateTitle: String,
        candidateArtist: String,
        queryTitle: String,
        queryArtist: String
    ) {
        #expect(matches(song(candidateTitle, candidateArtist), queryTitle, queryArtist))
    }

    /// YouTube files the track under its film and credits the lead singer; the catalogue holds the
    /// bare title credited to the duet.
    @Test
    func matchesAFilmCreditAgainstABareCatalogueListing() {
        #expect(
            matches(
                song("Paniyon Sa", "Atif Aslam, Tulsi Kumar", "4:07"),
                "Paniyon Sa (From \"Satyameva Jayate\")",
                "Atif Aslam",
                247
            )
        )
        #expect(
            matches(
                song("Paniyon Sa (From \"Satyameva Jayate\")", "Atif Aslam"),
                "Paniyon Sa",
                "Atif Aslam, Tulsi Kumar"
            )
        )
    }

    @Test(arguments: [
        ("Tum Hi Ho", "Arijit Singh", "Tum Hi Ho Full Song", "Arijit Singh"),
        ("Kesariya", "Arijit Singh", "Kesariya - Brahmastra | Official Video", "Arijit Singh"),
        // "Artist - Title" uploads: the head is the credit, not the song.
        ("Believer", "Imagine Dragons", "Imagine Dragons - Believer", "Imagine Dragons")
    ])
    func stripsUploadLabellingFromEitherSide(
        candidateTitle: String,
        candidateArtist: String,
        queryTitle: String,
        queryArtist: String
    ) {
        #expect(matches(song(candidateTitle, candidateArtist), queryTitle, queryArtist))
    }

    @Test
    func refusesDifferentSongsCoversAndSubstringArtists() {
        #expect(!matches(song("The Show Must Go On", "Queen"), "Bohemian Rhapsody", "Queen"))
        #expect(!matches(song("Hurt", "Johnny Cash"), "Hurt", "Nine Inch Nails"))
        #expect(!matches(song("No One Knows", "Queens of the Stone Age"), "No One Knows", "Queen"))
    }

    @Test
    func acceptsASharedArtistWhenCataloguesCreditDifferently() {
        #expect(matches(song("Numb / Encore", "Jay-Z & Linkin Park"), "Numb / Encore", "Linkin Park"))
    }

    /// Composer credit on one side, singer on the other, nothing shared: an exact runtime says they
    /// are one master; the remix and the cover from the same results don't agree on length.
    @Test
    func acceptsComposerCreditAgainstSingerCreditOnExactRuntime() {
        #expect(matches(song("Jhak Maar Ke", "Neeraj Shridhar", "3:53"), "Jhak Maar Ke", "Pritam", 233))
        #expect(!matches(song("Jhak Maar Ke", "Leo Lz Mix", "4:01"), "Jhak Maar Ke", "Pritam", 233))
        #expect(!matches(song("Jhak Maar Ke", "Neeraj Shridhar"), "Jhak Maar Ke", "Pritam"))
        #expect(!matches(song("Jhak Maar Ke", "Neeraj Shridhar", "3:53"), "Jhak Maar Ke", "Pritam", nil))
    }

    @Test
    func prefersACreditedMatchOverARuntimeVouchedOne() {
        let target = TrackMatcher.Target("Jhak Maar Ke", "Pritam, Neeraj Shridhar", durationSec: 233)
        let vouched = song("Jhak Maar Ke", "Some Uploader", "3:53")
        let credited = song("Jhak Maar Ke", "Neeraj Shridhar", "3:53")
        #expect(TrackMatcher.best([vouched, credited], target) == credited)
    }

    @Test(arguments: [
        ("Shape of You (Acoustic)", "Ed Sheeran", "Shape of You", "Ed Sheeran", false),
        ("Shape of You", "Ed Sheeran", "Shape of You (Acoustic)", "Ed Sheeran", false),
        ("Creep (Live)", "Radiohead", "Creep", "Radiohead", false),
        ("Faded", "Alan Walker", "Faded (Slowed + Reverb)", "Alan Walker", false),
        (
            "Apna Bana Le - Arijit Singh Vocals Only", "Arijit Singh, Sachin-Jigar",
            "Apna Bana Le (From \"Bhediya\")", "Arijit Singh", false
        ),
        ("Kesariya (Instrumental)", "Arijit Singh", "Kesariya", "Arijit Singh", false),
        ("Creep (Live)", "Radiohead", "Creep [Live]", "Radiohead", true)
    ])
    func handlesAlternateTakesAndStems(
        candidateTitle: String,
        candidateArtist: String,
        queryTitle: String,
        queryArtist: String,
        expected: Bool
    ) {
        #expect(matches(song(candidateTitle, candidateArtist), queryTitle, queryArtist) == expected)
    }

    @Test
    func treatsAnAlbumOrRadioVersionAsThePlainTrack() {
        #expect(matches(song("Africa", "Toto"), "Africa (Album Version)", "Toto"))
        #expect(matches(song("Clocks", "Coldplay"), "Clocks (Radio Edit)", "Coldplay"))
    }

    @Test
    func refusesACandidateWhoseRuntimeIsNowhereNear() {
        #expect(!matches(song("Levitating", "Dua Lipa", "1:00:12"), "Levitating", "Dua Lipa", 203))
        #expect(matches(song("Levitating", "Dua Lipa", "3:25"), "Levitating", "Dua Lipa", 203))
    }

    @Test
    func fallsBackToTitleAloneWhenNoArtistIsKnown() {
        #expect(matches(song("Clair de Lune", "Debussy"), "Clair de Lune", ""))
        #expect(!matches(song("Reverie", "Debussy"), "Clair de Lune", ""))
    }
}
