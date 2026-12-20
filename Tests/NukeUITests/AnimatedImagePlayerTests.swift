// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Combine
import Foundation
import Testing
@testable import Nuke
@testable import NukeUI

@Suite(.timeLimit(.minutes(5))) @MainActor
struct AnimatedImagePlayerTests {
    // MARK: Starting Up

    @Test func isPausedUntilPlayIsCalled() {
        let (player, clock) = AnimatedImageTest.makePlayer()

        #expect(player.isPlaying == false)
        clock.tick(10)
        #expect(player.currentFrameIndex == 0)
    }

    @Test func decodesTheFirstFrameWithoutPlaying() async {
        let (player, _) = AnimatedImageTest.makePlayer()
        #expect(player.image == nil)

        await player.waitUntilFull()

        #expect(player.image != nil)
        #expect(player.currentFrameIndex == 0)
    }

    @Test func doesNotFillTheBufferUntilItPlays() async {
        let (player, _) = AnimatedImageTest.makePlayer(frameCount: 8)

        await player.waitUntilFull()

        // The first frame is on screen, but nothing is playing, so the rest of
        // the window is not worth decoding or holding on to.
        #expect(player.image != nil)
        #expect(player.diagnostics.bufferCapacity == AnimatedImagePlayer.idleFrameCount)
        #expect(player.diagnostics.bufferedFrameCount == AnimatedImagePlayer.idleFrameCount)

        player.play()
        await player.waitUntilFull()

        #expect(player.diagnostics.bufferedFrameCount == 8)
    }

    @Test func playStartsTheClock() {
        let (player, clock) = AnimatedImageTest.makePlayer()

        player.play()

        #expect(player.isPlaying)
        #expect(clock.isPaused == false)
    }

    @Test func doesNotAdvanceUntilTheFirstFrameIsOnScreen() async {
        let (player, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.1, count: 4))
        player.play()

        // The clock is running, but nothing has been decoded yet: this time
        // belongs to the frame that is still on its way.
        clock.tick(0.5)
        #expect(player.currentFrameIndex == 0)
        #expect(player.completedLoopCount == 0)

        await player.waitUntilFull()
        clock.tick(0.1)

        #expect(player.currentFrameIndex == 1)
    }

    // MARK: Clock Rate

    @Test func asksTheClockForTwoTicksPerFrame() {
        // 10 frames a second, and a tick to spare for each of them.
        let (_, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.1, count: 4))

        #expect(clock.preferredFrameRate == 20)
    }

    @Test func asksTheClockForARateFasterThanASixtyHertzDisplay() {
        // 20 frames a second: below the rate a display link runs at by default
        // on a 120 Hz display, and the rate the timer clock schedules itself at
        // everywhere.
        let (_, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.05, count: 4))

        #expect(clock.preferredFrameRate == 40)
    }

    @Test func asksForNothingWhenTheAnimationIsFasterThanTheDisplay() {
        // 50 frames a second wants 100 ticks, which no display gives: the clock
        // runs at whatever rate it has and the animation keeps up as it can.
        let (_, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.02, count: 4))

        #expect(clock.preferredFrameRate == 0)
    }

    @Test func asksForAFasterClockWhenPlaybackIsSpedUp() {
        var options = AnimatedImagePlayer.Options()
        options.playbackRate = 2

        let (_, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.1, count: 4), options: options)

        #expect(clock.preferredFrameRate == 40)
    }

    // MARK: Clock Rate (Throttling)

    @Test func asksForACoarserClockWhileTheSystemIsThrottling() {
        // 20 frames a second would ask for 40 ticks; on battery it gets 30.
        let power = AnimatedImagePowerMonitor(isThrottling: true)

        let (_, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.05, count: 4), power: power)

        #expect(clock.preferredFrameRate == 30)
    }

    @Test func doesNotSlowDownAnAnimationSlowerThanTheThrottledClock() {
        // 10 frames a second asks for 20 ticks, which is already under the
        // ceiling: throttling clamps the rate, it doesn't halve it.
        let power = AnimatedImagePowerMonitor(isThrottling: true)

        let (_, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.1, count: 4), power: power)

        #expect(clock.preferredFrameRate == 20)
    }

    @Test func asksForACoarseClockWhileThrottlingEvenWhenTheAnimationIsFasterThanTheDisplay() {
        // An animation that gets no hint at all normally is deliberately run
        // on a 30 Hz clock here: its frames are stretched, none are skipped.
        let power = AnimatedImagePowerMonitor(isThrottling: true)

        let (_, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.02, count: 4), power: power)

        #expect(clock.preferredFrameRate == 30)
    }

    @Test func followsTheSystemStartingAndStoppingThrottling() {
        let power = AnimatedImagePowerMonitor(isThrottling: false)
        let (player, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.05, count: 4), power: power)
        player.play()

        #expect(clock.preferredFrameRate == 40)

        power.setThrottling(true)
        #expect(clock.preferredFrameRate == 30)

        power.setThrottling(false)
        #expect(clock.preferredFrameRate == 40)
    }

    @Test func keepsItsRateWhileThrottlingWhenTheOptionIsOff() {
        var options = AnimatedImagePlayer.Options()
        options.isPowerThrottlingEnabled = false
        let power = AnimatedImagePowerMonitor(isThrottling: true)

        let (_, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.05, count: 4), options: options, power: power)

        #expect(clock.preferredFrameRate == 40)

        power.setThrottling(false)
        #expect(clock.preferredFrameRate == 40)
    }

    // MARK: Timing

    @Test func holdsTheFrameUntilItsDelayHasPassed() async {
        let (player, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.1, count: 4))
        player.play()
        await player.waitUntilFull()

        clock.tick(0.05)
        #expect(player.currentFrameIndex == 0)

        clock.tick(0.06)
        #expect(player.currentFrameIndex == 1)
    }

    @Test func accumulatesTicksSmallerThanTheDelay() async {
        let (player, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.1, count: 4))
        player.play()
        await player.waitUntilFull()

        // A 0.1s frame on a 60 Hz display: the frame lasts as many refreshes as
        // it takes to cover the delay, and not one fewer.
        for _ in 0..<5 { clock.tick(1.0 / 60) }
        #expect(player.currentFrameIndex == 0)

        for _ in 0..<2 { clock.tick(1.0 / 60) }
        #expect(player.currentFrameIndex == 1)
    }

    @Test func honorsPerFrameDelays() async {
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 3, delays: [0.1, 0.5, 0.1])
        player.play()
        await player.waitUntilFull()

        clock.tick(0.1)
        #expect(player.currentFrameIndex == 1)

        clock.tick(0.2) // Not enough for the long frame
        #expect(player.currentFrameIndex == 1)

        clock.tick(0.3)
        #expect(player.currentFrameIndex == 2)
    }

    @Test func playbackRateScalesTime() async {
        var options = AnimatedImagePlayer.Options()
        options.playbackRate = 2
        let (player, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.1, count: 4), options: options)
        player.play()
        await player.waitUntilFull()

        clock.tick(0.05) // Worth 0.1s of animation
        #expect(player.currentFrameIndex == 1)

        clock.tick(0.05)
        #expect(player.currentFrameIndex == 2)
    }

    @Test func pauseStopsAdvancing() async {
        let (player, clock) = AnimatedImageTest.makePlayer()
        player.play()
        await player.waitUntilFull()
        clock.tick(0.1)
        #expect(player.currentFrameIndex == 1)

        player.pause()
        clock.tick(10)

        #expect(player.isPlaying == false)
        #expect(player.currentFrameIndex == 1)
    }

    // MARK: Falling Behind

    @Test func showsTheNextFrameHoweverLateTheTickIs() async {
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 8, delays: Array(repeating: 0.1, count: 8))
        player.play()
        await player.waitUntilFull()

        clock.tick(0.35) // Three frames' worth in one go

        // One frame on, not three: a stall is never made up by skipping.
        #expect(player.currentFrameIndex == 1)
        #expect(player.diagnostics.displayedFrameCount == 2) // The first frame, plus this one
    }

    @Test func givesTheFrameAfterALateTickItsWholeDelay() async {
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 8, delays: Array(repeating: 0.1, count: 8))
        player.play()
        await player.waitUntilFull()
        clock.tick(0.35)
        #expect(player.currentFrameIndex == 1)

        // The quarter second the tick was late by isn't owed to the next
        // frame: it is shown for its delay from now, give or take a tick. The
        // animation stretches by the stall rather than racing to make it up.
        clock.tick(0.08)
        #expect(player.currentFrameIndex == 1)

        clock.tick(0.02)
        #expect(player.currentFrameIndex == 2)
    }

    @Test func carriesOverWhatIsLeftOfATickThatCameOnTime() async {
        // A 70 ms frame on a 50 ms clock changes on the tick after its delay is
        // up, and the 30 ms of that tick it didn't need go to the next frame,
        // so that four frames take 300 ms and not 400.
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 8, delays: Array(repeating: 0.07, count: 8))
        clock.period = 0.05
        player.play()
        await player.waitUntilFull()

        var indexes: [Int] = []
        for _ in 0..<6 {
            clock.tick(0.05)
            indexes.append(player.currentFrameIndex)
        }

        #expect(indexes == [0, 1, 2, 2, 3, 4])
    }

    @Test func passesOverOnlyFramesShorterThanATick() async {
        // 20 ms frames on a 50 ms clock can't each be shown for a tick, and a
        // tick's worth of them going by at once is the display's limit, not
        // a stall to stretch through.
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 8, delays: Array(repeating: 0.02, count: 8))
        clock.period = 0.05
        player.play()
        await player.waitUntilFull()

        clock.tick(0.05)

        #expect(player.currentFrameIndex == 2)
    }

    @Test func showsEveryFrameOfAnAnimationFasterThanTheThrottledClock() async {
        // 20 ms frames on the 30 Hz clock the system's throttling holds a
        // player to. The display could have shown every one of them, so each
        // gets a tick: the animation plays at 30 fps instead of 50, and skips
        // nothing.
        let power = AnimatedImagePowerMonitor(isThrottling: true)
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 8, delays: Array(repeating: 0.02, count: 8), power: power)
        clock.period = 1.0 / 30
        player.play()
        await player.waitUntilFull()

        var indexes: [Int] = []
        for _ in 0..<8 {
            clock.tick(1.0 / 30)
            indexes.append(player.currentFrameIndex)
        }

        #expect(indexes == [1, 2, 3, 4, 5, 6, 7, 0])
        #expect(player.diagnostics.displayedFrameCount == 9)
    }

    @Test func passesOverFramesShorterThanATickOnceTheThrottlingStops() async {
        // GIVEN the same animation, a tick in
        let power = AnimatedImagePowerMonitor(isThrottling: true)
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 8, delays: Array(repeating: 0.02, count: 8), power: power)
        clock.period = 1.0 / 30
        player.play()
        await player.waitUntilFull()
        clock.tick(1.0 / 30)
        #expect(player.currentFrameIndex == 1)

        // WHEN the system stops throttling, and a tick as coarse arrives
        // before the clock has sped up
        power.setThrottling(false)
        clock.tick(1.0 / 30)

        // THEN a tick passes over what it is too coarse to show again
        #expect(player.currentFrameIndex == 3)
    }

    @Test func passesOverFramesShorterThanATickWhenThrottlingIsOff() async {
        var options = AnimatedImagePlayer.Options()
        options.isPowerThrottlingEnabled = false
        let power = AnimatedImagePowerMonitor(isThrottling: true)
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 8, delays: Array(repeating: 0.02, count: 8), options: options, power: power)
        clock.period = 0.05
        player.play()
        await player.waitUntilFull()

        clock.tick(0.05)

        #expect(player.currentFrameIndex == 2)
    }

    @Test func doesNotReplayTimeItSleptThrough() async {
        // A player that comes back from the background gets one enormous tick.
        // It moves on one frame, like any late tick, and counts one second of
        // the minute as playback, so that the frame rate it reports stays
        // honest.
        let delays = Array(repeating: 0.1, count: 20)
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 20, delays: delays)
        player.play()
        await player.waitUntilFull()

        clock.tick(60)

        #expect(player.currentFrameIndex == 1)
        #expect(player.diagnostics.playbackTime == AnimatedImagePlayer.maxTimeStep)
    }

    @Test func waitsForAFrameThatIsNotDecodedYet() async throws {
        // GIVEN a window of two frames, both decoded, and a decoder that isn't
        // producing the third
        let (player, clock, decoder) = AnimatedImageTest.makeGatedPlayer(
            frameCount: 4, delays: Array(repeating: 0.1, count: 4), options: .twoFrameBuffer
        )
        try await AnimatedImageTest.decode(0, of: player, with: decoder)
        try await AnimatedImageTest.decode(1, of: player, with: decoder)
        player.play()
        clock.tick(0.1)
        #expect(player.currentFrameIndex == 1)

        // WHEN the third frame is due
        clock.tick(0.1)

        // THEN the second stays on screen, and the miss is counted once
        // however long the wait
        #expect(player.currentFrameIndex == 1)
        #expect(player.diagnostics.bufferMissCount == 1)
        clock.tick(0.1)
        #expect(player.currentFrameIndex == 1)
        #expect(player.diagnostics.bufferMissCount == 1)
    }

    @Test func displaysALateFrameWhenItArrives() async throws {
        let (player, clock, decoder) = AnimatedImageTest.makeGatedPlayer(
            frameCount: 4, delays: Array(repeating: 0.1, count: 4), options: .twoFrameBuffer
        )
        try await AnimatedImageTest.decode(0, of: player, with: decoder)
        try await AnimatedImageTest.decode(1, of: player, with: decoder)
        player.play()
        clock.tick(0.1)
        clock.tick(0.1)
        let stale = Test.firstPixel(of: player.image)
        #expect(player.diagnostics.bufferMissCount == 1)

        try await AnimatedImageTest.decode(2, of: player, with: decoder)

        #expect(player.currentFrameIndex == 2)
        #expect(Test.firstPixel(of: player.image) != stale)
        #expect(player.diagnostics.displayedFrameCount == 3)
    }

    @Test func playsAtTheSpeedOfADecoderThatCannotKeepUp() async throws {
        // GIVEN an animation whose window holds two frames, so that nothing can
        // be decoded far enough ahead
        let (player, clock, decoder) = AnimatedImageTest.makeGatedPlayer(
            frameCount: 8, delays: Array(repeating: 0.1, count: 8), options: .twoFrameBuffer
        )
        try await AnimatedImageTest.decode(0, of: player, with: decoder)

        // WHEN a frame takes three frames' time to decode
        player.play()
        let late = try #require(player.store.currentDecode)
        for _ in 0..<3 { clock.tick(0.1) }
        #expect(player.currentFrameIndex == 0)
        #expect(player.diagnostics.bufferMissCount == 1)
        await decoder.release(1)
        await late.value

        // THEN it is shown when it arrives, for its whole delay from then: the
        // animation plays at the speed of the decoder, and every frame of it
        // is seen
        #expect(player.currentFrameIndex == 1)
        #expect(player.diagnostics.displayedFrameCount == 2)
        clock.tick(0.05)
        #expect(player.currentFrameIndex == 1)
        clock.tick(0.05)
        #expect(player.currentFrameIndex == 1) // Waiting on the one after it now
        #expect(player.diagnostics.bufferMissCount == 2)
    }

    @Test func aPausedPlayerStaysOnItsFrameWhenTheOneItWaitedForArrives() async throws {
        let (player, clock, decoder) = AnimatedImageTest.makeGatedPlayer(
            frameCount: 8, delays: Array(repeating: 0.1, count: 8), options: .twoFrameBuffer
        )
        try await AnimatedImageTest.decode(0, of: player, with: decoder)
        player.play()
        let late = try #require(player.store.currentDecode)
        clock.tick(0.1)
        #expect(player.diagnostics.bufferMissCount == 1)

        // A player paused mid-wait is on its frame deliberately...
        player.pause()
        await decoder.release(1)
        await late.value
        #expect(player.currentFrameIndex == 0)

        // ...and picks up the frame it was waiting for when played again.
        player.play()
        clock.tick(0.01)
        #expect(player.currentFrameIndex == 1)
    }

    // MARK: Frames

    @Test func framesAreSizedForTheScaleTheyWereDecodedFor() async throws {
        var options = AnimatedImagePlayer.Options()
        options.scale = 2
        let (player, _) = AnimatedImageTest.makePlayer(size: CGSize(width: 16, height: 16), options: options)
        await player.waitUntilFull()

        // A 16-pixel frame at scale 2 is 8 points across. One that reports its
        // pixel size instead draws at twice the size wherever nothing rescales
        // it – which on AppKit was every frame, because `NSImage` carries the
        // scale in its size and it was being given the size in pixels.
        let image = try #require(player.image)
        #expect(image.size == CGSize(width: 8, height: 8))
    }

    @Test func downsampledFramesAreTheSizeOfTheAnimation() async throws {
        var options = AnimatedImagePlayer.Options()
        options.scale = 2
        options.maxPixelSize = 4
        let (player, _) = AnimatedImageTest.makePlayer(size: CGSize(width: 16, height: 8), options: options)
        await player.waitUntilFull()

        // Fewer pixels, the same points: a frame decoded at a quarter of the
        // canvas is drawn at its size, so the layout doesn't change when it
        // replaces the still, or when a view decodes the frames again.
        let image = try #require(player.image)
        #expect(try #require(image.cgImage).width == 4)
        #expect(image.size == CGSize(width: 8, height: 4))
    }

    @Test func showsADifferentImageForEachFrame() async {
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 3)
        await player.waitUntilFull()
        let first = Test.firstPixel(of: player.image)
        #expect(first != nil)

        player.play()
        clock.tick(0.1)

        #expect(Test.firstPixel(of: player.image) != first)
    }

    @Test func callsOnFrameForEveryDisplayedFrame() async {
        let (player, clock) = AnimatedImageTest.makePlayer()
        var count = 0
        player.onFrame = { _ in count += 1 }
        player.play()
        await player.waitUntilFull()
        #expect(count == 1)

        clock.tick(0.1)
        clock.tick(0.1)

        #expect(count == 3)
    }

    // MARK: Looping

    @Test func loopsForever() async {
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 3, loopCount: 0)
        var loops: [Int] = []
        player.onLoop = { loops.append($0) }
        player.play()
        await player.waitUntilFull()

        for _ in 0..<9 { clock.tick(0.1) }

        #expect(loops == [1, 2, 3])
        #expect(player.isFinished == false)
        #expect(player.isPlaying)
    }

    @Test func stopsAfterTheNumberOfLoopsTheImageAsksFor() async {
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 3, loopCount: 2)
        var isFinished = false
        player.onFinish = { isFinished = true }
        player.play()
        await player.waitUntilFull()

        for _ in 0..<6 { clock.tick(0.1) }

        #expect(isFinished)
        #expect(player.isFinished)
        #expect(player.isPlaying == false)
        #expect(player.completedLoopCount == 2)
        // It stops on the last frame rather than snapping back to the first.
        #expect(player.currentFrameIndex == 2)
    }

    @Test func loopCountOverridesTheImage() async {
        var options = AnimatedImagePlayer.Options()
        options.loopCount = .finite(1)
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 3, loopCount: 0, options: options)
        player.play()
        await player.waitUntilFull()

        for _ in 0..<3 { clock.tick(0.1) }

        #expect(player.isFinished)
        #expect(player.completedLoopCount == 1)
    }

    @Test func aFiniteLoopCountCountsThePlaysNotTheRepeats() async {
        var options = AnimatedImagePlayer.Options()
        options.loopCount = .finite(2)
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 3, loopCount: 0, options: options)
        player.play()
        await player.waitUntilFull()

        for _ in 0..<3 { clock.tick(0.1) }

        #expect(player.isFinished == false)
        #expect(player.completedLoopCount == 1)

        for _ in 0..<3 { clock.tick(0.1) }

        #expect(player.isFinished)
        #expect(player.completedLoopCount == 2)
    }

    @Test func infiniteOverridesTheImagesLoopCount() async {
        var options = AnimatedImagePlayer.Options()
        options.loopCount = .infinite
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 3, loopCount: 1, options: options)
        player.play()
        await player.waitUntilFull()

        for _ in 0..<9 { clock.tick(0.1) }

        #expect(player.isFinished == false)
        #expect(player.completedLoopCount == 3)
    }

    @Test func playDoesNothingAfterFinishing() async {
        var options = AnimatedImagePlayer.Options()
        options.loopCount = .finite(1)
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 2, options: options)
        player.play()
        await player.waitUntilFull()
        for _ in 0..<2 { clock.tick(0.1) }
        #expect(player.isFinished)

        player.play()

        #expect(player.isPlaying == false)
    }

    @Test func restartPlaysItAgainFromTheStart() async {
        var options = AnimatedImagePlayer.Options()
        options.loopCount = .finite(1)
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 2, options: options)
        player.play()
        await player.waitUntilFull()
        for _ in 0..<2 { clock.tick(0.1) }
        #expect(player.isFinished)

        player.restart()

        #expect(player.isFinished == false)
        #expect(player.isPlaying)
        #expect(player.currentFrameIndex == 0)
        #expect(player.completedLoopCount == 0)
    }

    // MARK: Seeking

    @Test func seekMovesToTheFrame() async throws {
        let (player, _) = AnimatedImageTest.makePlayer(frameCount: 5)
        await player.waitUntilFull()

        player.seek(toFrame: 3)
        await player.waitUntilFull()

        // A player that isn't playing holds only the first frames, so the
        // seek lands on a frame that isn't decoded yet, and the frame goes on
        // screen when its decode arrives.
        #expect(player.currentFrameIndex == 3)
        let frame = try #require(player.store.frame(at: 3))
        #expect(Test.firstPixel(of: player.image) == Test.firstPixel(of: frame))
        #expect(player.diagnostics.displayedFrameCount == 2)
        #expect(player.diagnostics.bufferMissCount == 1)
    }

    @Test func seekClampsToTheAnimation() async {
        let (player, _) = AnimatedImageTest.makePlayer(frameCount: 5)

        player.seek(toFrame: 99)
        #expect(player.currentFrameIndex == 4)

        player.seek(toFrame: -3)
        #expect(player.currentFrameIndex == 0)
    }

    @Test func seekResetsTheTimeTowardsTheNextFrame() async {
        let (player, clock) = AnimatedImageTest.makePlayer(delays: Array(repeating: 0.1, count: 4))
        player.play()
        await player.waitUntilFull()
        clock.tick(0.09) // Almost a frame's worth of credit

        player.seek(toFrame: 2)
        clock.tick(0.05)

        #expect(player.currentFrameIndex == 2)
    }

    @Test func seekSurvivesTheDecodeItInterrupts() async throws {
        // GIVEN a decoder still working on the frame the animation was on
        let (player, _, decoder) = AnimatedImageTest.makeGatedPlayer(
            frameCount: 8, delays: Array(repeating: 0.1, count: 8), options: .twoFrameBuffer
        )
        try await AnimatedImageTest.decode(0, of: player, with: decoder)
        let firstFrame = Test.firstPixel(of: player.image)
        player.play()
        let interrupted = try #require(player.store.currentDecode)

        // WHEN the playhead is moved somewhere else and that decode lands after
        player.seek(toFrame: 5)
        await decoder.release(1)
        await interrupted.value

        // THEN the player is where it was asked to go, still showing the frame
        // it had: frame 1 is not the frame it is waiting on any more.
        #expect(player.currentFrameIndex == 5)
        #expect(Test.firstPixel(of: player.image) == firstFrame)
    }

    @Test func aSeekToAFrameStillDecodingHoldsTheOldFrameAndGivesTheNewOneItsWholeDelay() async throws {
        // GIVEN a playing animation whose window holds two frames, on its
        // first frame
        let (player, clock, decoder) = AnimatedImageTest.makeGatedPlayer(
            frameCount: 8, delays: Array(repeating: 0.1, count: 8), options: .twoFrameBuffer
        )
        try await AnimatedImageTest.decode(0, of: player, with: decoder)
        let firstFrame = Test.firstPixel(of: player.image)
        player.play()

        // WHEN a scrubber moves the playhead to a frame that isn't decoded,
        // and the clock keeps ticking while it decodes
        player.seek(toFrame: 5)
        let target = try #require(player.store.currentDecode)
        clock.tick(0.3)

        // THEN the frame it had stays on screen, and the wait isn't playback
        #expect(player.currentFrameIndex == 5)
        #expect(Test.firstPixel(of: player.image) == firstFrame)
        #expect(player.diagnostics.playbackTime == 0)
        #expect(player.diagnostics.bufferMissCount == 1)

        // WHEN the frame arrives
        await decoder.release(5)
        await target.value

        // THEN it is shown at once...
        let frame = try #require(player.store.frame(at: 5))
        #expect(Test.firstPixel(of: frame) != firstFrame)
        #expect(Test.firstPixel(of: player.image) == Test.firstPixel(of: frame))
        #expect(player.diagnostics.displayedFrameCount == 2)

        // ...for its whole delay from then, however long the wait was
        try await AnimatedImageTest.decode(6, of: player, with: decoder)
        clock.tick(0.09)
        #expect(player.currentFrameIndex == 5)
        clock.tick(0.02)
        #expect(player.currentFrameIndex == 6)
        #expect(player.diagnostics.bufferMissCount == 1)
    }

    @Test func restartSurvivesTheDecodeItInterrupts() async throws {
        let (player, _, decoder) = AnimatedImageTest.makeGatedPlayer(
            frameCount: 8, delays: Array(repeating: 0.1, count: 8), options: .twoFrameBuffer
        )
        try await AnimatedImageTest.decode(0, of: player, with: decoder)
        player.play()
        player.seek(toFrame: 3)
        let interrupted = try #require(player.store.currentDecode)

        player.restart()
        await decoder.release(3)
        await interrupted.value

        #expect(player.currentFrameIndex == 0)
    }

    @Test func seekPlaysAnAnimationThatHasFinished() async {
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 3, loopCount: 1)
        player.play()
        await player.waitUntilFull()
        for _ in 0..<3 { clock.tick(0.1) }
        #expect(player.isFinished)

        // Finished with the loops it was asked for, not with the animation:
        // without this, seeking and playing was a silent no-op and the only way
        // back was `restart()`, which gives up the position.
        player.seek(toFrame: 1)
        player.play()

        #expect(player.isFinished == false)
        #expect(player.isPlaying)
        #expect(player.currentFrameIndex == 1)
    }

    @Test func playsEveryFrameBeforeFinishingWithASlowDecoder() async throws {
        // GIVEN an animation that plays once, with a decoder that can't keep up
        var options = AnimatedImagePlayer.Options.twoFrameBuffer
        options.loopCount = .finite(1)
        let (player, clock, decoder) = AnimatedImageTest.makeGatedPlayer(
            frameCount: 3, delays: Array(repeating: 0.1, count: 3), options: options
        )
        try await AnimatedImageTest.decode(0, of: player, with: decoder)

        // WHEN the clock runs past the end of the loop before its frames arrive
        player.play()
        let second = try #require(player.store.currentDecode)
        for _ in 0..<3 { clock.tick(0.1) }

        // THEN it hasn't finished: a loop is every frame of it, so it is holding
        // the first frame for the second
        #expect(player.isFinished == false)
        #expect(player.currentFrameIndex == 0)

        await decoder.release(1)
        await second.value
        #expect(player.currentFrameIndex == 1)
        let last = try #require(player.store.currentDecode)
        clock.tick(0.1)
        await decoder.release(2)
        await last.value
        #expect(player.currentFrameIndex == 2)
        #expect(player.isFinished == false)

        // It finishes once the last frame has had its delay, and stays on it
        clock.tick(0.1)
        #expect(player.isFinished)
        #expect(player.currentFrameIndex == 2)
    }

    // MARK: Decode Priority

    @Test func decodesEveryFrameAtTheDefaultPriority() async throws {
        let (player, _, decoder) = AnimatedImageTest.makeGatedPlayer(frameCount: 4)
        player.play()
        let onScreen = try #require(player.store.currentDecode)

        // The frame a playhead is sitting on, which nothing is on screen
        // without.
        #expect(await decoder.priority(of: 0) == .medium)

        await decoder.release(0)
        await onScreen.value

        // And the read-ahead behind it, at the same priority: a step between
        // the two separates nothing, and above the default a wall of
        // animations competes with the main thread that has to draw it.
        #expect(await decoder.priority(of: 1) == .medium)
    }

    // MARK: Observation

    @Test func publishesASeek() async {
        let (player, _) = AnimatedImageTest.makePlayer(frameCount: 5)
        await player.waitUntilFull()
        var changes = 0
        let observer = player.objectWillChange.sink { changes += 1 }

        player.seek(toFrame: 3)

        #expect(changes == 1)
        observer.cancel()
    }

    @Test func publishesWhenTheAnimationFinishes() async {
        var options = AnimatedImagePlayer.Options()
        options.loopCount = .finite(1)
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 2, options: options)
        player.play()
        await player.waitUntilFull()
        var changes = 0
        let observer = player.objectWillChange.sink { changes += 1 }

        for _ in 0..<2 { clock.tick(0.1) }

        #expect(player.isFinished)
        #expect(changes > 0)
        observer.cancel()
    }

    @Test func publishesNothingWhileTheAnimationRuns() async {
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 4)
        player.play()
        await player.waitUntilFull()
        var changes = 0
        let observer = player.objectWillChange.sink { changes += 1 }

        for _ in 0..<6 { clock.tick(0.1) }

        // Six frames and a completed loop, and nothing was published: a view
        // observing the player is not redrawn on the frame clock.
        #expect(player.currentFrameIndex == 2)
        #expect(player.completedLoopCount == 1)
        #expect(changes == 0)
        observer.cancel()
    }

    // MARK: Diagnostics

    @Test func reportsBufferAndDecodeStatistics() async throws {
        let (player, _) = AnimatedImageTest.makePlayer(frameCount: 4, size: CGSize(width: 16, height: 16))
        player.play()
        await player.waitUntilFull()

        let diagnostics = player.diagnostics
        #expect(diagnostics.frameCount == 4)
        #expect(diagnostics.bufferedFrameCount == 4)
        #expect(diagnostics.bufferCapacity == 4)
        #expect(diagnostics.isFullyBuffered)
        #expect(diagnostics.decodedFrameCount == 4)
        #expect(diagnostics.bufferedByteCount == 4 * (try #require(AnimatedImageTest.bytesPerFrame(of: player))))
        #expect(diagnostics.lastDecodeDuration > 0)
        #expect(diagnostics.averageDecodeDuration > 0)
        #expect(diagnostics.maxDecodeDuration >= diagnostics.averageDecodeDuration)
    }

    @Test func reportsTheEffectiveFrameRate() async {
        let (player, clock) = AnimatedImageTest.makePlayer(frameCount: 4, delays: Array(repeating: 0.1, count: 4))
        player.play()
        await player.waitUntilFull()

        for _ in 0..<4 { clock.tick(0.1) }

        // Four frames over 0.4s of playback, plus the frame shown before the
        // clock started, is a shade over the nominal 10 fps.
        #expect(player.diagnostics.playbackTime == 0.4)
        #expect(player.diagnostics.effectiveFrameRate > 9)
    }

    @Test func memoryWarningShrinksTheBuffer() async throws {
        let pool = AnimatedImageFramePool()
        let (player, _) = AnimatedImageTest.makePlayer(frameCount: 8, pool: pool)
        player.play()
        await player.waitUntilFull()
        #expect(player.diagnostics.bufferedFrameCount == 8)
        let bytesPerFrame = try #require(AnimatedImageTest.bytesPerFrame(of: player))

        pool.reduceMemoryUsage()

        #expect(player.diagnostics.bufferCapacity == 2)
        #expect(player.diagnostics.bufferedFrameCount == 2)
        #expect(player.diagnostics.bufferedByteCount == 2 * bytesPerFrame)
    }

    @Test func givesTheBufferBackOnceTheMemoryPressureHasPassed() async throws {
        let pool = AnimatedImageFramePool()
        pool.memoryPressureGracePeriod = 0.01
        let (player, _) = AnimatedImageTest.makePlayer(frameCount: 8, pool: pool)
        player.play()
        await player.waitUntilFull()

        pool.reduceMemoryUsage()
        #expect(player.diagnostics.bufferCapacity == 2)

        // A memory warning arrives while the app is active, usually on the very
        // screen the animation is on. Waiting for the app to be backgrounded
        // and come back is waiting for something that mostly doesn't happen,
        // and an animation that is up all session – a sticker, a spinner –
        // would re-decode every frame of every loop for the rest of it.
        await waitUntil { player.diagnostics.bufferCapacity != 2 }
        #expect(player.diagnostics.bufferCapacity == 8)
        await player.waitUntilFull()
        #expect(player.diagnostics.bufferedFrameCount == 8)
    }

    @Test func releasingTheBufferHoldsTheFrameOnScreenAndTheNextOne() async throws {
        let (player, _) = AnimatedImageTest.makePlayer(frameCount: 8)
        player.play()
        await player.waitUntilFull()
        #expect(player.diagnostics.bufferedFrameCount == 8)

        player.pause()
        player.keepsFullBuffer = false

        // What a view that has scrolled off screen costs: a still, and the
        // frame that lets playback resume without a stall.
        #expect(player.diagnostics.bufferedFrameCount == AnimatedImagePlayer.idleFrameCount)

        player.play()
        await player.waitUntilFull()

        #expect(player.diagnostics.bufferedFrameCount == 8)
    }
}
