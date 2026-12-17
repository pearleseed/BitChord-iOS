Test fixtures for DownloadsTests. Load with FixtureLoader(bundle: .module).

tidal_starboy_lossless.mpd  Tidal's DASH manifest for The Weeknd's "Starboy" at quality=LOSSLESS
                            (September 2026, the Android OfflineDashTest's fixture), signed URLs
                            shortened. Timeline, timescale, $Number$ template and &amp; are verbatim.
itag140_init_segment.mp4    The first 1,019 bytes of dQw4w9WgXcQ itag 140 from googlevideo (ftyp, moov
                            with mvex, sidx; no samples), as recorded by StreamResolutionTests on
                            2026-09-26. Its moov declares 213.08 s in mvhd/tkhd/mdhd, which is what
                            FragmentedMP4Durations zeroes.
sample.dsf                  Spec-valid synthetic DSD64 stereo DSF 1.01 sample (4 blocks/ch silence
                            pattern + ID3v2.3 title/artist/album) for FormatEligibilityTests.
sample.dff                  Spec-valid synthetic DSD64 stereo DSDIFF 1.5 sample (FRM8/FVER/PROP/DIIN/DSD)
                            for FormatEligibilityTests.
sample.webm                 Synthetic 1.5 s 440 Hz sine WebM/Opus file with Matroska title/artist/album
                            tags (generated via ffmpeg libopus) for FormatEligibilityTests.
sample_truncated.dsf        First 40 bytes of sample.dsf (truncated mid-header).
sample_truncated.dff        First 40 bytes of sample.dff (truncated mid-header).
sample_truncated.webm       First 96 bytes of sample.webm (truncated mid-container).
sample_truncated.m4a        First 96 bytes of a synthetic AAC M4A (truncated mid-container, missing moov).

Everything else the tests need (AAC, FLAC and WAV files, fMP4 segments, covers) is generated on the
spot by DownloadTestSupport.swift with AVAudioFile / AVAssetWriter / CoreGraphics.
