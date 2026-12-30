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

    func testKeyActivityRecoversWhenEngineStoppedMidTyping() {
        // Engine stopped while user is actively typing (wasIdle == false):
        // should throttle within minRecoveryInterval, then sync to heal.
        let throttled = BluetoothAudioKeepAlivePolicy.keyActivitySyncAction(
            wasIdle: false,
            isEngineRunning: false,
            isInterrupted: false,
            interruptionAge: nil,
            sinceLastSync: 0.2
        )
        XCTAssertFalse(throttled.shouldSync)
        XCTAssertFalse(throttled.clearStaleInterruption)

        let recover = BluetoothAudioKeepAlivePolicy.keyActivitySyncAction(
            wasIdle: false,
            isEngineRunning: false,
            isInterrupted: false,
            interruptionAge: nil,
            sinceLastSync: BluetoothAudioKeepAlivePolicy.minRecoveryInterval
        )
        XCTAssertTrue(recover.shouldSync)
        XCTAssertFalse(recover.clearStaleInterruption)
    }

    func testKeyActivityRecoversFromStaleInterruptionWithoutEndedNotification() {
        let tooEarly = BluetoothAudioKeepAlivePolicy.keyActivitySyncAction(
            wasIdle: false,
            isEngineRunning: false,
            isInterrupted: true,
            interruptionAge: 0.5,
            sinceLastSync: 3.0
        )
        XCTAssertFalse(tooEarly.shouldSync)
        XCTAssertFalse(tooEarly.clearStaleInterruption)

        let stale = BluetoothAudioKeepAlivePolicy.keyActivitySyncAction(
            wasIdle: false,
            isEngineRunning: false,
            isInterrupted: true,
            interruptionAge: BluetoothAudioKeepAlivePolicy.staleInterruptionRetryInterval,
            sinceLastSync: BluetoothAudioKeepAlivePolicy.staleInterruptionRetryInterval
        )
        XCTAssertTrue(stale.shouldSync)
        XCTAssertTrue(stale.clearStaleInterruption)
    }

    func testKeyActivityPeriodicHealthCheckWhenRunning() {
        let healthy = BluetoothAudioKeepAlivePolicy.keyActivitySyncAction(
            wasIdle: false,
            isEngineRunning: true,
            isInterrupted: false,
            interruptionAge: nil,
            sinceLastSync: 1.0
        )
        XCTAssertFalse(healthy.shouldSync)

        let healthCheck = BluetoothAudioKeepAlivePolicy.keyActivitySyncAction(
            wasIdle: false,
            isEngineRunning: true,
            isInterrupted: false,
            interruptionAge: nil,
            sinceLastSync: BluetoothAudioKeepAlivePolicy.activeHealthCheckInterval
        )
        XCTAssertTrue(healthCheck.shouldSync)
    }

    func testKeepAliveCarrierIsNonZeroAndInaudible() {
        let peak = BluetoothAudioKeepAlivePolicy.keepAliveSample(phase: .pi / 2.0)
        let trough = BluetoothAudioKeepAlivePolicy.keepAliveSample(phase: 3.0 * .pi / 2.0)
        XCTAssertGreaterThan(abs(peak), 3.0e-5) // Above 16-bit PCM 1 LSB so DTX does not gate it
        XCTAssertLessThanOrEqual(abs(peak), 5.0e-5) // Below -86 dBFS (inaudible)
        XCTAssertEqual(peak, -trough, accuracy: 1.0e-7) // Zero DC offset
    }
}
