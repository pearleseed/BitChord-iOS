import MediaPlayer
import SwiftUI
import UIKit
import XCTest

@testable import BitChord

/// The volume bar in Now Playing (`PlayerVolumeRow`) and in the output sheet (`SystemVolumeRow`)
/// renders via `PlayerVolumeSlider` (backed by `PlayerThinSlider`) while `PlayerVolumeModel`
/// bridges to a nearly invisible `PlayerVolumeDriverView` (`MPVolumeView`) to drive real system
/// volume and track `AVAudioSession.outputVolume` and route-slider updates.
@MainActor
final class VolumeBarAlignmentTests: XCTestCase {
    func testClampsLevelAndStepsWithinBounds() {
        let model = PlayerVolumeModel()
        model.drag(to: 1.4)
        XCTAssertEqual(model.level, 1.0, accuracy: 0.0001)
        model.drag(to: -0.2)
        XCTAssertEqual(model.level, 0.0, accuracy: 0.0001)
        model.endDrag()

        model.step(by: PlayerVolumeModel.accessibilityStep)
        XCTAssertEqual(model.level, PlayerVolumeModel.accessibilityStep, accuracy: 0.0001)
        model.step(by: -1.0)
        XCTAssertEqual(model.level, 0.0, accuracy: 0.0001)
        model.step(by: 2.0)
        XCTAssertEqual(model.level, 1.0, accuracy: 0.0001)
    }

    func testDragIgnoresSystemVolumeUntilEnded() {
        let model = PlayerVolumeModel()
        model.drag(to: 0.35)
        XCTAssertTrue(model.dragging)

        model.systemChanged(0.85)
        XCTAssertEqual(model.level, 0.35, accuracy: 0.0001)

        model.endDrag()
        XCTAssertFalse(model.dragging)

        model.systemChanged(0.85)
        XCTAssertEqual(model.level, 0.85, accuracy: 0.0001)
    }

    func testAttachedSliderReceivesDraggedAndSteppedValues() {
        final class TargetSpy: NSObject {
            var events = 0
            @objc func onChange() { events += 1 }
        }

        let model = PlayerVolumeModel()
        let slider = UISlider()
        slider.value = 0.25
        let spy = TargetSpy()
        slider.addTarget(spy, action: #selector(TargetSpy.onChange), for: .valueChanged)

        model.attach(slider)
        XCTAssertEqual(model.level, 0.25, accuracy: 0.0001)

        model.drag(to: 0.65)
        XCTAssertEqual(slider.value, 0.65, accuracy: 0.001)
        XCTAssertEqual(spy.events, 1)
        model.endDrag()

        model.step(by: PlayerVolumeModel.accessibilityStep)
        XCTAssertEqual(slider.value, Float(0.65 + PlayerVolumeModel.accessibilityStep), accuracy: 0.001)
        XCTAssertEqual(spy.events, 2)
    }

    func testPlayerVolumeRowAndSliderRenderInHost() {
        let rowHost = hostAndLayOut(PlayerVolumeRow(), size: CGSize(width: 340, height: 44))
        assertRendered(rowHost, "PlayerVolumeRow")

        let sliderHost = hostAndLayOut(
            PlayerVolumeSlider(model: PlayerVolumeModel()), size: CGSize(width: 300, height: 44))
        assertRendered(sliderHost, "PlayerVolumeSlider")

        let driver = PlayerVolumeDriverView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        driver.layoutIfNeeded()
        XCTAssertEqual(driver.bounds.size, CGSize(width: 44, height: 44))
    }
}
