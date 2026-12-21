// SPDX-License-Identifier: MIT
pragma solidity 0.8.4;

import "forge-std/Test.sol";
// Patched Playground contracts: Exploit still runs the same stale-timestamp
// closeAnytime attack, but RouterView is compiled against the patched
// BufferRouter (publisher timestamp must be within MAX_DELAY_FOR_ASSET_PRICE).
import "../patch/src/test/55636-h-04-closeanytime-timestamp-is-never-validated-against-curre.sol";
import "../src/core/BufferBinaryOptions.sol";
import "../src/interfaces/Interfaces.sol";

// Patch verification for finding 55636 (H-04: closeAnytime never validates the
// closing timestamp against the current time). The control (the attack succeeds
// on the original code) is the PoC's own test,
// test/55636-h-04-closeanytime-timestamp-is-never-validated-against-curre_exp.sol.
//
// Run offline: forge test --offline -vv
contract PoC_55636_PatchTest is Test {
    uint256 internal constant STRIKE = 1_000e8;
    uint256 internal constant AMOUNT = 100e6;
    uint256 internal constant FEE = 60e6;
    uint256 internal constant QUEUED = 1_000;
    uint256 internal constant PERIOD = 3_600; // expiration = 4600
    address internal constant TRADER = address(0xA11CE);

    function _params(
        Exploit exploit,
        uint256 optId,
        uint256 price,
        bool isAbove,
        uint256 ts
    ) internal view returns (IBufferRouter.CloseAnytimeParams memory cap) {
        IBufferRouter.CloseTradeParams memory ctp = IBufferRouter.CloseTradeParams({
            optionId: optId,
            targetContract: address(exploit.options()),
            closingPrice: price,
            isAbove: isAbove,
            marketDirectionSignInfo: IBufferRouter.SignInfo({signature: hex"01", timestamp: ts}),
            publisherSignInfo: IBufferRouter.SignInfo({signature: hex"01", timestamp: ts})
        });
        cap = IBufferRouter.CloseAnytimeParams({
            closeTradeParams: ctp,
            userSignInfo: IBufferRouter.SignInfo({signature: hex"01", timestamp: ts})
        });
    }

    function _attest(Exploit exploit, IBufferRouter.CloseAnytimeParams memory cap, uint256 queueId) internal {
        exploit.oneCT().approve(
            exploit.router().closeAnytimeDigest("ETHUSD", cap.userSignInfo.timestamp, cap.closeTradeParams.optionId)
        );
        exploit.oneCT().approve(exploit.router().marketDirectionDigest(cap.closeTradeParams, queueId));
        exploit.publisher().approve(
            exploit.router().publisherDigest(
                "ETHUSD",
                cap.closeTradeParams.publisherSignInfo.timestamp,
                cap.closeTradeParams.closingPrice
            )
        );
    }

    function _close(Exploit exploit, IBufferRouter.CloseAnytimeParams memory cap) internal {
        IBufferRouter.CloseAnytimeParams[] memory arr = new IBufferRouter.CloseAnytimeParams[](1);
        arr[0] = cap;
        exploit.router().closeAnytime(arr);
    }

    function _state(Exploit exploit, uint256 optId) internal view returns (uint256 s) {
        (IBufferBinaryOptions.State st,,,,,,,) = exploit.options().options(optId);
        s = uint256(st);
    }

    function _open(Exploit exploit, address user, uint256 queueId) internal returns (uint256 optId) {
        exploit.registrar().setOneCT(user, address(exploit.oneCT()));
        exploit.usdc().mint(address(exploit.options()), FEE);
        optId = exploit.router().seedOption(
            address(exploit.options()),
            user,
            address(exploit.oneCT()),
            queueId,
            STRIKE,
            AMOUNT,
            FEE,
            QUEUED,
            PERIOD
        );
    }

    /// Same attack, patched router: the stale t=4700 publisher timestamp is
    /// rejected, run() reverts on "not exercised", and the attacker gets 0 USDC.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockUSDC_S usdc = exploit.usdc();
        BufferBinaryPool pool = exploit.pool();

        // Same clock as the Playground setup and the original PoC.
        vm.warp(50_000);

        uint256 poolBefore = usdc.balanceOf(address(pool));
        vm.expectRevert(bytes("not exercised"));
        exploit.run();

        // run() reverts, so its state changes roll back. The LP deposit from the
        // constructor is still in the pool and the attacker received no USDC.
        assertEq(usdc.balanceOf(address(exploit)), 0, "attacker got nothing");
        assertEq(usdc.balanceOf(address(pool)), poolBefore, "LP USDC intact");
        assertEq(pool.lockedAmount(), 0, "no payout lock consumed");
        assertEq(exploit.proven(), false, "harm flag unset");

        // Replay the stale close on a fresh stack without run()'s require, and
        // check the option stays Active.
        Exploit replay = new Exploit();
        vm.warp(50_000);
        uint256 optId = _open(replay, address(replay), 1);
        IBufferRouter.CloseAnytimeParams memory stale = _params(replay, optId, 1_500e8, true, 4_700);
        _attest(replay, stale, 1);
        uint256 poolReplay = replay.usdc().balanceOf(address(replay.pool()));
        _close(replay, stale);
        assertEq(_state(replay, optId), uint256(IBufferBinaryOptions.State.Active), "stale close skipped");
        assertEq(replay.usdc().balanceOf(address(replay)), 0, "replay attacker unpaid");
        assertEq(replay.usdc().balanceOf(address(replay.pool())), poolReplay, "replay pool unpaid");
        assertEq(replay.pool().lockedAmount(), AMOUNT, "locked amount still held");
    }

    /// Honest closeAnytime with a current publisher timestamp still works:
    /// an OTM option expires worthless and an ITM option pays the locked amount.
    function test_patched_freshTimestampCloseStillWorks() public {
        Exploit exploit = new Exploit();
        vm.warp(50_000);

        uint256 otmId = _open(exploit, TRADER, 11);
        IBufferRouter.CloseAnytimeParams memory otm = _params(exploit, otmId, 900e8, true, block.timestamp);
        _attest(exploit, otm, 11);
        uint256 traderBefore = exploit.usdc().balanceOf(TRADER);
        _close(exploit, otm);
        assertEq(exploit.usdc().balanceOf(TRADER) - traderBefore, 0, "OTM current-price close pays 0");
        assertEq(_state(exploit, otmId), uint256(IBufferBinaryOptions.State.Expired), "OTM expired");

        uint256 itmId = _open(exploit, TRADER, 12);
        IBufferRouter.CloseAnytimeParams memory itm = _params(exploit, itmId, 1_500e8, true, block.timestamp);
        _attest(exploit, itm, 12);
        traderBefore = exploit.usdc().balanceOf(TRADER);
        uint256 poolBefore = exploit.usdc().balanceOf(address(exploit.pool()));
        _close(exploit, itm);
        assertEq(exploit.usdc().balanceOf(TRADER) - traderBefore, AMOUNT, "ITM current-price close pays locked amount");
        assertEq(poolBefore - exploit.usdc().balanceOf(address(exploit.pool())), AMOUNT, "pool paid the ITM option");
        assertEq(_state(exploit, itmId), uint256(IBufferBinaryOptions.State.Exercised), "ITM exercised");
    }

    /// A publisher timestamp inside the 60s window is accepted; one outside it
    /// leaves the option Active so a later fresh close can still settle it.
    function test_patched_windowBoundaryAndLaterHonestClose() public {
        Exploit exploit = new Exploit();
        vm.warp(50_000);

        uint256 nearId = _open(exploit, TRADER, 21);
        IBufferRouter.CloseAnytimeParams memory near =
            _params(exploit, nearId, 1_500e8, true, block.timestamp - 60);
        _attest(exploit, near, 21);
        uint256 traderBefore = exploit.usdc().balanceOf(TRADER);
        _close(exploit, near);
        assertEq(exploit.usdc().balanceOf(TRADER) - traderBefore, AMOUNT, "timestamp 60s old still accepted");
        assertEq(_state(exploit, nearId), uint256(IBufferBinaryOptions.State.Exercised), "near-window close exercised");

        uint256 staleId = _open(exploit, TRADER, 22);
        IBufferRouter.CloseAnytimeParams memory stale = _params(exploit, staleId, 1_500e8, true, 4_700);
        _attest(exploit, stale, 22);
        traderBefore = exploit.usdc().balanceOf(TRADER);
        _close(exploit, stale);
        assertEq(exploit.usdc().balanceOf(TRADER) - traderBefore, 0, "stale timestamp pays nothing");
        assertEq(_state(exploit, staleId), uint256(IBufferBinaryOptions.State.Active), "stale close leaves option Active");

        IBufferRouter.CloseAnytimeParams memory honest =
            _params(exploit, staleId, 900e8, true, block.timestamp);
        _attest(exploit, honest, 22);
        _close(exploit, honest);
        assertEq(_state(exploit, staleId), uint256(IBufferBinaryOptions.State.Expired), "later honest close expires OTM");
        assertEq(exploit.usdc().balanceOf(TRADER) - traderBefore, 0, "honest OTM close still pays 0");
    }
}
