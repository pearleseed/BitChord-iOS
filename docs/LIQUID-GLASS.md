# Liquid Glass review

## Why the two sheets looked flat

Both screenshots show a system presentation at the medium detent. The grabber and inset edges come from the presentation controller. The surface inside those edges was supplied separately by BitChord.

- Switch account requested thin material in ProfileSwitcher, with a solid system background when Reduce Dynamic Blur was enabled.
- Audio output requested ultra-thin material in NowPlayingScreen and forced a 26-point corner radius in AudioOutputSheet. Its dark appearance supports white labels and the volume control.
- A SwiftUI material can blur the background while still replacing the system's adaptive sheet surface. The empty space below the actions comes from the medium detent. It is independent of the material.

[Apple’s SwiftUI design session](https://developer.apple.com/videos/play/wwdc2025/323/) describes adaptive presentations. The [presentation guidance](https://developer.apple.com/videos/play/wwdc2025/284/?time=811) recommends removing custom sheet backgrounds. On iOS 26 and later, AdaptiveSheetBackground leaves the system presentation in control. A sheet can look more opaque at full height or over a uniform dark page. The app's Reduce Dynamic Blur preference explicitly requests a solid background. Earlier systems retain the previous materials when blur is enabled.

## Other surfaces reviewed

| Surface | Finding and decision |
| --- | --- |
| Song actions | The opaque palette base and blurred cover filled the sheet. Keep artwork-derived accents and dividers, letting iOS supply the surface. |
| Lyrics provider and offset | A 90% dark overlay obscured the material. Retain dark appearance for white controls and limit the overlay to older systems. |
| Lyrics sources, translation language, audio pipeline | Remove explicit materials on modern systems. These open at full height, so translucency can be minimal. Both entry points to the pipeline use the same policy. |
| Listen Together members | Let the fitted sheet manage its surface and preserve dark appearance. |
| Account dialogs and party server editor | These custom overlays contain fields and actions. Apply one glass surface per dialog, keeping the scrim and dismissal logic. |
| Queue selection and undo | Use one surface around each floating bar. Inner actions keep separate contrast and hit targets. |
| Album, playlist, artist and local music controls | Use interactive glass on the custom frosted buttons. Group nearby effects while preserving their existing dimensions and the prominent white Play control on collection pages. |
| Tab bar and mini player | The tab bar uses system styling. The mini player already has a native accessory path and a custom glass fallback. |
| Home shortcuts, artist statistics, current-track glyphs, error banners and queue notices | Keep inline controls and status content visually distinct from floating navigation. The same applies to rows inside sheets. |
| Full-screen player and alert covers | Transparent covers reveal the page during dismissal or behind a custom dialog. Replacing these with sheet material would obscure that content. |

## Visual checks

SheetPresentationTests opens each sheet over a contrasting gradient and saves an XCTest attachment. Inspect the background near the bottom and sides, where no rows cover it. The tests check presentation geometry. They do not measure refraction.

For device QA, compare medium and large heights over busy artwork and a dark library. Repeat with light and dark appearance, large Dynamic Type, Increased Contrast, Reduce Transparency and the app's Reduce Dynamic Blur preference. Verify that account actions scroll, the output row opens the system route picker, volume remains adjustable and the nested pipeline dismisses back to the output sheet.
