import AVFAudio
import XCTest
@testable import ShuiShuiKeyboardUI

final class BluetoothAudioKeepAliveTests: XCTestCase {
    func testBluetoothAudioPortClassification() {
        XCTAssertTrue(BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort(.bluetoothA2DP))
        XCTAssertTrue(BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort(.bluetoothLE))
        XCTAssertTrue(BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort(.bluetoothHFP))

        XCTAssertFalse(BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort(.builtInSpeaker))
        XCTAssertFalse(BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort(.builtInReceiver))
        XCTAssertFalse(BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort(.headphones))
        XCTAssertFalse(BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort(.airPlay))
    }

    func testShouldKeepAliveWhenAllConditionsMet() {
        XCTAssertTrue(
            BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                isKeyboardVisible: true,
                soundEnabled: true,
                hasFullAccess: true,
                isBluetoothRoute: true,
                isOtherAudioPlaying: false,
                isIdle: false,
                isInterrupted: false
            )
        )
    }

    func testShouldNotKeepAliveWhenAnyPreconditionFails() {
        // Hidden keyboard
        XCTAssertFalse(
            BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                isKeyboardVisible: false,
                soundEnabled: true,
                hasFullAccess: true,
                isBluetoothRoute: true,
                isOtherAudioPlaying: false,
                isIdle: false,
                isInterrupted: false
            )
        )
        // Sound disabled
        XCTAssertFalse(
            BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                isKeyboardVisible: true,
                soundEnabled: false,
                hasFullAccess: true,
                isBluetoothRoute: true,
                isOtherAudioPlaying: false,
                isIdle: false,
                isInterrupted: false
            )
        )
        // Full access disabled (sandbox blocks AVAudioSession)
        XCTAssertFalse(
            BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                isKeyboardVisible: true,
                soundEnabled: true,
                hasFullAccess: false,
                isBluetoothRoute: true,
                isOtherAudioPlaying: false,
                isIdle: false,
                isInterrupted: false
            )
        )
        // Built-in speaker (not Bluetooth)
        XCTAssertFalse(
            BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                isKeyboardVisible: true,
                soundEnabled: true,
                hasFullAccess: true,
                isBluetoothRoute: false,
                isOtherAudioPlaying: false,
                isIdle: false,
                isInterrupted: false
            )
        )
        // Music/video already keeping A2DP active
        XCTAssertFalse(
            BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                isKeyboardVisible: true,
                soundEnabled: true,
                hasFullAccess: true,
                isBluetoothRoute: true,
                isOtherAudioPlaying: true,
                isIdle: false,
                isInterrupted: false
            )
        )
        // Idle timeout elapsed
        XCTAssertFalse(
            BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                isKeyboardVisible: true,
                soundEnabled: true,
                hasFullAccess: true,
                isBluetoothRoute: true,
                isOtherAudioPlaying: false,
                isIdle: true,
                isInterrupted: false
            )
        )
        // Audio interruption active (call/Siri)
        XCTAssertFalse(
            BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                isKeyboardVisible: true,
                soundEnabled: true,
                hasFullAccess: true,
                isBluetoothRoute: true,
                isOtherAudioPlaying: false,
                isIdle: false,
                isInterrupted: true
            )
        )
    }
}
