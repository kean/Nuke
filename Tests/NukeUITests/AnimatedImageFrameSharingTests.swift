// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import CoreGraphics
import Foundation
import Testing
@testable import Nuke
@testable import NukeUI

/// What every player of one animation shares: the decoded frames, the decoder
/// that produces them, and the share of the pool they are held in.
@Suite(.timeLimit(.minutes(5))) @MainActor
struct AnimatedImageFrameSharingTests: AnimatedImagePoolSuite {
    /// The frames of the animations these tests build: 32×32, four bytes a
    /// pixel. Every limit below is written as a number of them.
    static let bytesPerFrame = 32 * 32 * 4
    static let frameSize = CGSize(width: 32, height: 32)

    let pool = AnimatedImageFramePool()

    // MARK: Sharing the Frames

    @Test func aSecondPlayerFindsTheFramesTheFirstDecoded() async throws {
        let source = Test.animatedGIFSource(frameCount: 6, size: Self.frameSize)
        let first = makePlayer(source: source)
        await first.waitUntilFull()

        let second = makePlayer(source: source)

        // Nothing left to do: every frame it wants is already in memory.
        #expect(second.diagnostics.bufferedFrameCount == 6)
        #expect(second.diagnostics.decodedFrameCount == 0)
        #expect(second.store.frame(at: 3) === first.store.frame(at: 3))
    }

    @Test func aSecondPlayerShowsTheFrameTheFirstDecoded() async throws {
        // No decode is coming for a frame already in memory, so nothing else
        // would ever put it on screen.
        let source = Test.animatedGIFSource(frameCount: 6, size: Self.frameSize)
        let first = makePlayer(source: source)
        await first.waitUntilFull()

        let (second, _) = makeIdlePlayer(source: source)

        #expect(second.image != nil)
        #expect(second.diagnostics.displayedFrameCount == 1)
    }

    @Test func aSharedFrameIsCountedOnce() async throws {
        let source = Test.animatedGIFSource(frameCount: 6, size: Self.frameSize)
        let first = makePlayer(source: source)
        let second = makePlayer(source: source)
        await first.waitUntilFull()

        // Both players are drawing from all six frames...
        #expect(first.diagnostics.bufferedFrameCount == 6)
        #expect(second.diagnostics.bufferedFrameCount == 6)
        // ...and six frames is what they cost.
        #expect(pool.totalCost == first.diagnostics.bufferedByteCount)
        #expect(pool.animationCount == 1)
        #expect(pool.playerCount == 2)
    }

    @Test func aScreenOfOneAnimationCostsOneAnimation() throws {
        // The case the sharing exists for: twenty copies of a sticker used to
        // get a twentieth of the budget each.
        let pool = makePool(frames: 40)
        let source = Test.animatedGIFSource(frameCount: 30, size: Self.frameSize)

        let players = (0..<20).map { _ in makePlayer(source: source, pool: pool) }

        #expect(players.allSatisfy { $0.diagnostics.bufferCapacity == 30 })
        #expect(pool.animationCount == 1)
    }

    @Test func twentyDifferentAnimationsStillDivideTheBudget() throws {
        // What is shared is one animation, not the pool.
        let pool = makePool(frames: 40)

        let players = (0..<20).map { _ in
            makePlayer(source: Test.animatedGIFSource(frameCount: 30, size: Self.frameSize), pool: pool)
        }

        #expect(players.allSatisfy { $0.diagnostics.bufferCapacity == 2 })
        #expect(pool.animationCount == 20)
    }

    @Test func aSizeTheAnimationIsAlreadyInsideOfSharesWithNoSizeAtAll() throws {
        // A view that worked out a limit larger than the animation downsamples
        // nothing, which is what a view that asked for no limit does too.
        let source = Test.animatedGIFSource(frameCount: 4, size: CGSize(width: 32, height: 32))
        var generous = AnimatedImagePlayer.Options()
        generous.maxPixelSize = 512

        _ = makePlayer(source: source)
        _ = makePlayer(source: source, options: generous)

        #expect(pool.animationCount == 1)
    }

    // MARK: Sharing Across Sizes

    @Test func aSmallerViewDrawsFromTheFramesALargerOneDecoded() async throws {
        // A frame decoded for a larger view answers a smaller one, which
        // scales it as it draws it, so the same sticker drawn a little smaller
        // in one place than another is decoded once.
        let source = Test.animatedGIFSource(frameCount: 4, size: CGSize(width: 64, height: 64))
        let bubble = makePlayer(source: source)
        await bubble.waitUntilFull()

        var small = AnimatedImagePlayer.Options()
        small.maxPixelSize = 48
        let avatar = makePlayer(source: source, options: small)

        #expect(avatar.store === bubble.store)
        #expect(pool.animationCount == 1)
        #expect(avatar.diagnostics.decodedFrameCount == 0)
        #expect(avatar.diagnostics.bufferedFrameCount == 4)
    }

    @Test func theSmallerViewPaysTheLargerOnesBytes() async throws {
        // The trade: nothing is decoded twice, and the frames the avatar holds
        // are the bubble's – 64 pixels of them, not the 48 it asked for.
        let source = Test.animatedGIFSource(frameCount: 4, size: CGSize(width: 64, height: 64))
        let bubble = makePlayer(source: source)
        await bubble.waitUntilFull()

        var small = AnimatedImagePlayer.Options()
        small.maxPixelSize = 48
        let avatar = makePlayer(source: source, options: small)

        let frame = try #require(avatar.store.frame(at: 0))
        #expect(frame.width == 64)
        #expect(avatar.store.bytesPerFrame == bubble.store.bytesPerFrame)
    }

    @Test func aViewDoesNotJoinFramesFarLargerThanItAskedFor() throws {
        // The avatar would hold the hero's frames – sixteen times the pixels
        // it asked for – for the rest of its life, and re-decode them at the
        // hero's price whenever the animation has to be windowed.
        let source = Test.animatedGIFSource(frameCount: 4, size: CGSize(width: 64, height: 64))
        let hero = makePlayer(source: source)

        var small = AnimatedImagePlayer.Options()
        small.maxPixelSize = 16
        let avatar = makePlayer(source: source, options: small)

        #expect(avatar.store !== hero.store)
        #expect(avatar.store.bytesPerFrame < hero.store.bytesPerFrame)
        #expect(pool.animationCount == 2)
    }

    @Test func aLargerViewDoesNotDrawFromASmallerOnesFrames() throws {
        // They would have to be scaled up, which is not a picture worth
        // showing, so the larger view decodes a set of its own – and the set
        // the smaller view is playing from stays where it is.
        let source = Test.animatedGIFSource(frameCount: 4, size: CGSize(width: 64, height: 64))
        var small = AnimatedImagePlayer.Options()
        small.maxPixelSize = 16
        let avatar = makePlayer(source: source, options: small)

        let bubble = makePlayer(source: source)

        #expect(bubble.store !== avatar.store)
        #expect(pool.animationCount == 2)
    }

    @Test func aViewJoinsFramesUpToTwiceTheSizeItAskedForAndNoFurther() throws {
        // The boundary of what a smaller view pays for in bytes: twice the
        // longest side it asked for answers it, a pixel short of half doesn't.
        let source = Test.animatedGIFSource(frameCount: 4, size: CGSize(width: 64, height: 64))
        let fullSize = makePlayer(source: source)
        var half = AnimatedImagePlayer.Options()
        half.maxPixelSize = 32
        var lessThanHalf = AnimatedImagePlayer.Options()
        lessThanHalf.maxPixelSize = 31

        let atHalf = makePlayer(source: source, options: half)
        let belowHalf = makePlayer(source: source, options: lessThanHalf)

        #expect(atHalf.store === fullSize.store)
        #expect(belowHalf.store !== fullSize.store)
        #expect(belowHalf.store.bytesPerFrame < fullSize.store.bytesPerFrame)
        #expect(pool.animationCount == 2)
    }

    @Test func aViewTakesTheSmallestFramesThatCoverIt() throws {
        // Two sets already exist that both answer it, and the cheapest one is
        // the one it joins: a view never pays for more pixels than it has to.
        let source = Test.animatedGIFSource(frameCount: 4, size: CGSize(width: 64, height: 64))
        var medium = AnimatedImagePlayer.Options()
        medium.maxPixelSize = 32
        var large = AnimatedImagePlayer.Options()
        large.maxPixelSize = 48
        let mediumView = makePlayer(source: source, options: medium)
        let largeView = makePlayer(source: source, options: large)
        #expect(pool.animationCount == 2)

        // Both sets are within twice the size it asks for.
        var small = AnimatedImagePlayer.Options()
        small.maxPixelSize = 24
        let smallView = makePlayer(source: source, options: small)

        #expect(smallView.store === mediumView.store)
        #expect(smallView.store !== largeView.store)
        #expect(pool.animationCount == 2)
    }

    @Test func aViewDoesNotDrawFromLargerFramesDrawnDifferently() throws {
        // Size is not the only thing that has to cover: two views drawing the
        // animation differently must not be handed each other's frames,
        // whatever size they are.
        let source = Test.animatedGIFSource(frameCount: 4, size: CGSize(width: 64, height: 64))
        var tinted = AnimatedImagePlayer.Options()
        tinted.frameTransform = AnimatedImageFrameTransform(identifier: "tint") { $0 }
        _ = makePlayer(source: source, options: tinted)

        var small = AnimatedImagePlayer.Options()
        small.maxPixelSize = 16
        _ = makePlayer(source: source, options: small)

        #expect(pool.animationCount == 2)
    }

    @Test func theFramesOfALargerViewThatHasGoneAnswerASmallerOne() async throws {
        // The frames outlive the player that decoded them, and a view that
        // wants fewer pixels than they hold still finds them.
        let source = Test.animatedGIFSource(frameCount: 4, size: CGSize(width: 64, height: 64))
        var bubble: AnimatedImagePlayer? = makePlayer(source: source)
        await bubble?.waitUntilFull()
        bubble = nil
        await drainPendingWork()

        var small = AnimatedImagePlayer.Options()
        small.maxPixelSize = 48
        let avatar = makePlayer(source: source, options: small)

        #expect(avatar.diagnostics.bufferedFrameCount == 4)
        #expect(avatar.diagnostics.decodedFrameCount == 0)
        #expect(pool.animationCount == 1)
    }

    // MARK: Sharing the Decoder

    @Test func twoPlayersOnTheSameFrameDecodeItOnce() async throws {
        let source = Test.animatedGIFSource(frameCount: 4, size: Self.frameSize)
        let decoder = GatedFrameDecoder(source: source)
        let first = makePlayer(source: source, decoder: decoder)
        let second = makePlayer(source: source)
        #expect(first.store === second.store)

        for index in 0..<4 { await decoder.release(index) }
        await first.waitUntilFull()

        // Four frames, four decodes, two players.
        #expect(await decoder.decodeCount == 4)
        #expect(first.diagnostics.bufferedFrameCount == 4)
        #expect(second.diagnostics.bufferedFrameCount == 4)
    }

    @Test func aScreenOfOneAnimationIsDecodedOnce() async throws {
        let source = Test.animatedGIFSource(frameCount: 12, size: Self.frameSize)
        let decoder = GatedFrameDecoder(source: source)
        let first = makePlayer(source: source, decoder: decoder)
        let rest = (0..<19).map { _ in makePlayer(source: source) }

        for index in 0..<12 { await decoder.release(index) }
        await first.waitUntilFull()

        // Twelve decodes for twenty players, and one bitmap apiece.
        #expect(await decoder.decodeCount == 12)
        #expect(rest.allSatisfy { $0.diagnostics.bufferedFrameCount == 12 })
        #expect(rest.allSatisfy { $0.store.frame(at: 0) === first.store.frame(at: 0) })
        #expect(pool.totalCost == first.diagnostics.bufferedByteCount)
    }

    @Test func aFrameIsOfferedToEveryPlayerWaitingForIt() async throws {
        let source = Test.animatedGIFSource(frameCount: 4, size: Self.frameSize)
        let decoder = GatedFrameDecoder(source: source)
        let first = makePlayer(source: source, decoder: decoder)
        let second = makePlayer(source: source)
        var reported = 0
        second.onFrame = { _ in reported += 1 }

        try await AnimatedImageTest.decode(0, of: first, with: decoder)

        // The player that didn't schedule the decode is handed the frame too.
        #expect(reported == 1)
        #expect(second.image != nil)
    }

    @Test func theFramesAreDecodedInPlaybackOrder() async throws {
        // What makes the first frames appear first, rather than the animation
        // waiting on a window filled in whatever order the players joined.
        let source = Test.animatedGIFSource(frameCount: 4, size: Self.frameSize)
        let decoder = GatedFrameDecoder(source: source)
        let player = makePlayer(source: source, decoder: decoder)

        for index in 0..<4 { await decoder.release(index) }
        await player.waitUntilFull()

        #expect(await decoder.startedIndexes == [0, 1, 2, 3])
    }

    @Test func aPlayerLeftWaitingGetsTheDecodeTheOtherOneTookWithIt() async throws {
        // Two frames of pool, so the two playheads scatter across windows that
        // share nothing: the decode in flight is one player's, and the other is
        // waiting on a frame nobody else is asking for. The waiting player asks
        // once and then waits, so the decode the released one takes with it has
        // to be replaced where it is cancelled – the division a release asks
        // for reaches a store only when its share changes size, and here it
        // doesn't.
        let pool = makePool(frames: 2)
        let source = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        let decoder = GatedFrameDecoder(source: source)
        let (first, clock) = makeIdlePlayer(source: source, pool: pool, decoder: decoder)
        first.play()

        // The first frame is displayed and the read-ahead behind it starts.
        await decoder.release(0)
        await first.store.currentDecode?.value

        var second: AnimatedImagePlayer? = makePlayer(source: source, pool: pool)
        second?.seek(toFrame: 10)

        // The read-ahead lands, and what follows it is the second player's
        // playhead: the only frame a window starts on that isn't decoded.
        await decoder.release(1)
        await first.store.currentDecode?.value

        // The first player shows the frame it read ahead and then runs out.
        clock.tick(1)
        clock.tick(1)
        #expect(first.currentFrameIndex == 1)

        second = nil
        await drainPendingWork()

        #expect(first.store.currentDecode != nil)
        await decoder.release(2)
        await first.store.currentDecode?.value

        #expect(first.currentFrameIndex == 2)
    }

    // MARK: Playheads

    @Test func playheadsThatAgreeCostOneWindow() throws {
        // Four frames of pool for an animation of twenty: one window of the
        // read-ahead, whichever of the two players is asked.
        let pool = makePool(frames: 4)
        let source = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        let first = makePlayer(source: source, pool: pool)
        let second = makePlayer(source: source, pool: pool)

        first.seek(toFrame: 4)
        second.seek(toFrame: 4)

        #expect(first.diagnostics.bufferCapacity == AnimatedImagePlayer.readAheadFrameCount + 1)
        #expect(second.diagnostics.bufferCapacity == AnimatedImagePlayer.readAheadFrameCount + 1)
    }

    @Test func playheadsThatScatterSplitTheWindow() throws {
        // Half the animation apart, so the two windows share nothing and the
        // four frames are two each – short of the read-ahead a player alone
        // would keep.
        let pool = makePool(frames: 4)
        let source = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        let first = makePlayer(source: source, pool: pool)
        let second = makePlayer(source: source, pool: pool)

        first.seek(toFrame: 0)
        second.seek(toFrame: 10)

        #expect(first.diagnostics.bufferCapacity == 2)
        #expect(second.diagnostics.bufferCapacity == 2)
    }

    @Test func playheadsThatDriftApartByOneKeepAlmostEverything() throws {
        // The windows still overlap almost exactly, so what the second player
        // costs is the one frame the first one isn't holding – not a second
        // window. Dividing by the number of playheads would have left two each.
        let pool = makePool(frames: 4)
        let source = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        let first = makePlayer(source: source, pool: pool)
        let second = makePlayer(source: source, pool: pool)

        first.seek(toFrame: 0)
        second.seek(toFrame: 1)

        #expect(first.diagnostics.bufferCapacity == AnimatedImagePlayer.readAheadFrameCount + 1)
        #expect(second.diagnostics.bufferCapacity == AnimatedImagePlayer.readAheadFrameCount + 1)
    }

    @Test func aPausedCopyElsewhereLeavesThePlayingOneItsReadAhead() throws {
        // Five frames of pool: a window of the read-ahead for the copy that is
        // playing and the two frames a copy nobody is watching holds, which is
        // exactly what the store asked for. Measured at one length for both
        // playheads, the two windows wouldn't fit, and the playing copy would
        // be cut to two frames with one of the five never used.
        let pool = makePool(frames: 5)
        let source = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        let playing = makePlayer(source: source, pool: pool)
        let (paused, _) = makeIdlePlayer(source: source, pool: pool)
        paused.seek(toFrame: 10)

        #expect(playing.store.allotment == 5 * Self.bytesPerFrame)
        #expect(paused.diagnostics.bufferCapacity == AnimatedImagePlayer.idleFrameCount)
        #expect(playing.diagnostics.bufferCapacity == AnimatedImagePlayer.readAheadFrameCount + 1)
    }

    @Test func aPausedCopyElsewhereLeavesThePlayingOneItsOwnBudget() throws {
        // The same with room to spare: the playing copy is held to a window by
        // its own `maxBufferSize`, and the copy nobody is watching must not
        // take a frame of that window.
        let pool = makePool(frames: 1000)
        let source = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        var options = AnimatedImagePlayer.Options()
        options.maxBufferSize = 5 * Self.bytesPerFrame
        let playing = makePlayer(source: source, options: options, pool: pool)
        let (paused, _) = makeIdlePlayer(source: source, pool: pool)
        paused.seek(toFrame: 10)

        #expect(playing.diagnostics.bufferCapacity == AnimatedImagePlayer.readAheadFrameCount + 1)
    }

    @Test func aPausedCopyElsewhereDoesNotClaimTheFramesBetween() async throws {
        // Eighteen frames of pool. One copy of the twenty-frame animation plays
        // from the start and another sits paused halfway through. What the
        // store can use is a window of the read-ahead and the two frames the
        // paused copy holds, and the only thing worth asking for beyond that is
        // the whole animation, which doesn't fit. Counted as the frames between
        // the playheads, it would be handed twelve – and hold five of them, a
        // window short of the whole animation being capped at the read-ahead –
        // while the thirteen-frame animation that fits in what is left would
        // be held to a window.
        let pool = makePool(frames: 18)
        let shared = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        let other = Test.animatedGIFSource(frameCount: 13, size: Self.frameSize)
        let playing = makePlayer(source: shared, pool: pool)
        let (paused, _) = makeIdlePlayer(source: shared, pool: pool)
        paused.seek(toFrame: 10)
        let single = makePlayer(source: other, pool: pool)

        #expect(playing.store.allotment == 5 * Self.bytesPerFrame)
        #expect(playing.diagnostics.bufferCapacity == AnimatedImagePlayer.readAheadFrameCount + 1)
        #expect(paused.diagnostics.bufferCapacity == AnimatedImagePlayer.idleFrameCount)
        #expect(single.diagnostics.bufferCapacity == 13)

        await playing.waitUntilFull()
        await single.waitUntilFull()
        #expect(pool.totalCost == 18 * Self.bytesPerFrame)
    }

    @Test func aPausedCopyElsewhereLeavesTheAnimationWhole() throws {
        // Room for the animation twice over. The copy nobody is watching sits
        // on a frame the playing copy hasn't reached; the store asks for every
        // frame all the same, and a division made for an animation arriving
        // leaves it whole.
        let pool = makePool(frames: 40)
        let source = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        let playing = makePlayer(source: source, pool: pool)
        let (paused, _) = makeIdlePlayer(source: source, pool: pool)
        paused.seek(toFrame: 10)
        #expect(playing.diagnostics.bufferCapacity == 20)

        let sticker = makePlayer(source: Test.animatedGIFSource(frameCount: 2, size: Self.frameSize), pool: pool)

        #expect(sticker.diagnostics.bufferCapacity == 2)
        #expect(playing.diagnostics.bufferCapacity == 20)
    }

    @Test func copiesInStepAskForOneWindowBetweenThem() throws {
        // Sixteen frames of pool. The four copies play in step, so what they
        // need is one window of the read-ahead – three frames – and the other
        // animation fits whole in what is left. Asking for a window each, they
        // would have claimed twelve of the sixteen and held the other animation
        // to a window it gains nothing from: the windows are handed out before
        // anything is held whole, so the over-claim comes out of the budget the
        // whole animations are held in.
        let pool = makePool(frames: 16)
        let shared = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        let other = Test.animatedGIFSource(frameCount: 12, size: Self.frameSize)

        let copies = (0..<4).map { _ in makePlayer(source: shared, pool: pool) }
        let single = makePlayer(source: other, pool: pool)

        #expect(copies.allSatisfy { $0.diagnostics.bufferCapacity == AnimatedImagePlayer.readAheadFrameCount + 1 })
        #expect(single.diagnostics.bufferCapacity == 12)
    }

    @Test func copiesThatFallIntoStepGiveTheDifferenceBack() throws {
        // Ten frames of pool. The two copies start half the animation apart,
        // which is two windows to keep, and the seven-frame animation is left
        // with a window of its own. Once the copies meet they need one window
        // between them, and what that frees is exactly what the small animation
        // needs to be held whole – so the division is made again rather than
        // waiting for a player to come or go.
        let pool = makePool(frames: 10)
        let shared = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        let first = makePlayer(source: shared, pool: pool)
        let second = makePlayer(source: shared, pool: pool)
        second.seek(toFrame: 10)
        let single = makePlayer(source: Test.animatedGIFSource(frameCount: 7, size: Self.frameSize), pool: pool)
        #expect(single.diagnostics.bufferCapacity == AnimatedImagePlayer.readAheadFrameCount + 1)

        second.seek(toFrame: first.currentFrameIndex)

        #expect(single.diagnostics.bufferCapacity == 7)
    }

    @Test func scatteredPlayheadsCostNothingWhenTheAnimationFits() throws {
        // Where they are only matters while the animation has to be windowed.
        let pool = makePool(frames: 100)
        let source = Test.animatedGIFSource(frameCount: 20, size: Self.frameSize)
        let first = makePlayer(source: source, pool: pool)
        let second = makePlayer(source: source, pool: pool)

        first.seek(toFrame: 0)
        second.seek(toFrame: 10)

        #expect(first.diagnostics.bufferCapacity == 20)
        #expect(second.diagnostics.bufferCapacity == 20)
    }

    @Test func playheadsOnEveryFrameClaimTheAnimationOnce() async throws {
        // However many players there are and wherever they are, a store never
        // asks for more than the whole animation – here, a dozen of them
        // spread over eight frames, some of them on the same one.
        let pool = makePool(frames: 100)
        let source = Test.animatedGIFSource(frameCount: 8, size: Self.frameSize)
        let players = (0..<12).map { _ in makePlayer(source: source, pool: pool) }

        for (index, player) in players.enumerated() {
            player.seek(toFrame: index % 8)
        }

        let store = players[0].store
        #expect(store.demand == 8 * Self.bytesPerFrame)
        #expect(store.allotment == 8 * Self.bytesPerFrame)
        #expect(players.allSatisfy { $0.diagnostics.bufferCapacity == 8 })
        await players[0].waitUntilFull()
        #expect(pool.totalCost == 8 * Self.bytesPerFrame)
    }

    @Test func aPlayerStartsWhereTheOthersAlreadyAre() async throws {
        let source = Test.animatedGIFSource(frameCount: 8, size: CGSize(width: 8, height: 8))
        let (first, clock) = makeIdlePlayer(source: source)
        await first.waitUntilFull()
        first.play()
        await first.waitUntilFull()
        for _ in 0..<3 { clock.tick(0.1) }
        #expect(first.currentFrameIndex == 3)

        let (second, _) = makeIdlePlayer(source: source)

        #expect(second.currentFrameIndex == 3)
    }

    @Test func aPlayerThatJoinsMidAnimationShowsTheFrameItJoinsOn() async throws {
        let source = Test.animatedGIFSource(frameCount: 8, size: CGSize(width: 8, height: 8))
        let (first, clock) = makeIdlePlayer(source: source)
        first.play()
        await first.waitUntilFull()
        for _ in 0..<3 { clock.tick(0.1) }

        let (second, secondClock) = makeIdlePlayer(source: source)
        second.play()

        // On screen from the start, and for its whole delay rather than
        // skipped for the one after it.
        #expect(second.currentFrameIndex == 3)
        #expect(second.image != nil)
        secondClock.tick(0.1)
        #expect(second.currentFrameIndex == 4)
        #expect(second.diagnostics.displayedFrameCount == 2)
    }

    @Test func aPlayerCanBeToldToStartAtTheBeginning() async throws {
        let source = Test.animatedGIFSource(frameCount: 8, size: CGSize(width: 8, height: 8))
        let (first, clock) = makeIdlePlayer(source: source)
        await first.waitUntilFull()
        first.play()
        await first.waitUntilFull()
        for _ in 0..<3 { clock.tick(0.1) }

        var options = AnimatedImagePlayer.Options()
        options.isSynchronizationEnabled = false
        let (second, _) = makeIdlePlayer(source: source, options: options)

        #expect(second.currentFrameIndex == 0)
    }

    @Test func aPlayerStartsAtTheBeginningWhenNothingElseIsPlaying() async throws {
        // A player that hasn't started is showing its first frame, not a
        // position worth falling in behind.
        let source = Test.animatedGIFSource(frameCount: 8, size: CGSize(width: 8, height: 8))
        let (first, _) = makeIdlePlayer(source: source)
        await first.waitUntilFull()

        let (second, _) = makeIdlePlayer(source: source)

        #expect(second.currentFrameIndex == 0)
    }

    @Test func aCopyOfAFinishedAnimationPlaysItFromTheBeginning() async throws {
        // A GIF that declares no loop count plays once, and the copy that has
        // played it stays on its last frame: the same sticker in a second
        // message.
        let source = Test.animatedGIFSource(frameCount: 4, loopCount: nil, size: CGSize(width: 8, height: 8))
        #expect(source.loopCount == 1)
        let (first, firstClock) = makeIdlePlayer(source: source)
        first.play()
        await first.waitUntilFull()
        for _ in 0..<8 { firstClock.tick(0.1) }
        #expect(first.isFinished)

        let (second, clock) = makeIdlePlayer(source: source)
        second.play()
        var shown = [second.currentFrameIndex]
        for _ in 0..<8 {
            clock.tick(0.1)
            if shown.last != second.currentFrameIndex {
                shown.append(second.currentFrameIndex)
            }
        }

        #expect(shown == [0, 1, 2, 3])
        #expect(second.isFinished)
    }

    @Test func aPlayerDoesNotStartWhereAPausedCopyStopped() async throws {
        // A copy that isn't moving has no frame to keep up with: falling in
        // behind it would only start the animation partway through.
        let source = Test.animatedGIFSource(frameCount: 8, size: CGSize(width: 8, height: 8))
        let (first, clock) = makeIdlePlayer(source: source)
        first.play()
        await first.waitUntilFull()
        for _ in 0..<3 { clock.tick(0.1) }
        first.pause()
        #expect(first.currentFrameIndex == 3)

        let (second, _) = makeIdlePlayer(source: source)

        #expect(second.currentFrameIndex == 0)
    }

    // MARK: Outliving the Players

    @Test func theFramesOutliveThePlayerThatDecodedThem() async throws {
        // A cell that scrolls off and comes back used to re-decode the whole
        // animation. The frames stay until the pool needs the room.
        let source = Test.animatedGIFSource(frameCount: 6, size: Self.frameSize)
        var first: AnimatedImagePlayer? = makePlayer(source: source)
        await first?.waitUntilFull()
        let cost = pool.totalCost

        first = nil
        await drainPendingWork()

        #expect(pool.playerCount == 0)
        #expect(pool.totalCost == cost) // Still there, waiting for a second look

        let second = makePlayer(source: source)

        #expect(second.diagnostics.bufferedFrameCount == 6)
        #expect(second.diagnostics.decodedFrameCount == 0)
    }

    @Test func theFramesOutliveAPlayerReleasedWhileAFrameIsLanding() async throws {
        // The player goes in the very job that delivers the last frame, so the
        // frame lands before the pool has swept the player out of the store.
        // The store is idle all the same, and an idle store keeps everything.
        let source = Test.animatedGIFSource(frameCount: 4, size: Self.frameSize)
        let decoder = MainActorGatedFrameDecoder()
        var player: AnimatedImagePlayer? = makePlayer(source: source, decoder: decoder)
        let store = try #require(player?.store)
        for index in 0..<3 {
            decoder.release(index)
            await store.currentDecode?.value
        }
        #expect(store.decodedFrameCount(in: 0..<4) == 3)
        let decode = try #require(store.currentDecode)

        decoder.willReturn = { index in
            if index == 3 { player = nil }
        }
        decoder.release(3)
        await decode.value
        await drainPendingWork()

        #expect(pool.playerCount == 0)
        #expect(store.decodedFrameCount(in: 0..<4) == 4)
        #expect(pool.totalCost == store.byteCount)
    }

    @Test func theFramesGoWhenTheAnimationDoes() async throws {
        var source: AnimatedImageSource? = Test.animatedGIFSource(frameCount: 6, size: Self.frameSize)
        var player: AnimatedImagePlayer? = makePlayer(source: try #require(source))
        await player?.waitUntilFull()
        #expect(pool.totalCost > 0)

        // Nothing refers to the animation any more – the pipeline's cache has
        // let it go – so the frames decoded from it are worth nothing.
        player = nil
        source = nil
        await drainPendingWork()
        pool.rebalance()

        #expect(pool.animationCount == 0)
        #expect(pool.totalCost == 0)
    }

    @Test func theFramesNobodyIsPlayingAreTheFirstToGoBack() async throws {
        let pool = makePool(frames: 8)
        let kept = Test.animatedGIFSource(frameCount: 8, size: Self.frameSize)
        let dropped = Test.animatedGIFSource(frameCount: 8, size: Self.frameSize)
        var idle: AnimatedImagePlayer? = makePlayer(source: dropped, pool: pool)
        await idle?.waitUntilFull()
        idle = nil
        await drainPendingWork()

        // The pool is full of frames nobody is watching when a player arrives
        // that needs them.
        let playing = makePlayer(source: kept, pool: pool)
        await playing.waitUntilFull()

        #expect(playing.diagnostics.bufferedFrameCount == 8)
        #expect(pool.totalCost <= pool.costLimit)
    }

    // MARK: Helpers

    private func makePool(frames: Int) -> AnimatedImageFramePool {
        AnimatedImageFramePool(costLimit: frames * Self.bytesPerFrame)
    }
}

/// A decoder on the main actor – which the protocol allows – that hands over a
/// frame once the test releases it, and says so just before it does.
///
/// A frame then lands in the same job it is returned in, so a test can release
/// a player as a frame lands and know the decode reaches the store before the
/// division the release asks for.
@MainActor
private final class MainActorGatedFrameDecoder: AnimatedImageFrameDecoding {
    private var gates: [Int: CheckedContinuation<Void, Never>] = [:]
    private var released: Set<Int> = []

    /// Called with the index of the frame about to be returned.
    var willReturn: ((Int) -> Void)?

    func decode(at index: Int) async -> CGImage? {
        if released.remove(index) == nil {
            await withCheckedContinuation { gates[index] = $0 }
        }
        willReturn?(index)
        return SolidColor.red.makeImage(size: CGSize(width: 8, height: 8))
    }

    /// Lets the decode of the given frame finish, whether or not it has started.
    func release(_ index: Int) {
        if let gate = gates.removeValue(forKey: index) {
            gate.resume()
        } else {
            released.insert(index)
        }
    }
}
