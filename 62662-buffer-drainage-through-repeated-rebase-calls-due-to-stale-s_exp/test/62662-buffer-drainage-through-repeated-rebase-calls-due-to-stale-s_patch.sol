// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the `oldD > newD` branch of
// SelfPeggingAsset.rebase() now writes `balances` and `totalSupply` before it takes the
// gap from the buffer, the fix NUTS Finance shipped in tapio-eth commit 46eb22ba.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/62662-buffer-drainage-through-repeated-rebase-calls-due-to-stale-s.sol";

// Patch verification for finding 62662 (buffer drainage through repeated rebase calls).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62662-buffer-drainage-through-repeated-rebase-calls-due-to-stale-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract BufferDrainagePatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    uint256 internal constant A_COEFF = 100;
    uint256 internal constant INITIAL_D = 1000;
    uint256 internal constant LIVE_BALANCE = 900;
    uint256 internal constant INITIAL_BUFFER = 1000;

    function _deployPool(uint256 liveBalance)
        internal
        returns (SelfPeggingAsset spa, LPTokenDouble poolToken, MiniToken underlying)
    {
        underlying = new MiniToken("Underlying", "UND");
        ConstantExchangeRateProvider erp = new ConstantExchangeRateProvider();
        poolToken = new LPTokenDouble();
        poolToken.seedBuffer(INITIAL_BUFFER);

        address[] memory tokens = new address[](1);
        tokens[0] = address(underlying);
        uint256[] memory precisions = new uint256[](1);
        precisions[0] = 1;
        IExchangeRateProvider[] memory erps = new IExchangeRateProvider[](1);
        erps[0] = erp;

        spa = new SelfPeggingAsset(tokens, precisions, erps, poolToken, A_COEFF, INITIAL_D);
        poolToken.addPool(address(spa));
        underlying.mint(address(spa), liveBalance);
    }

    /// Same attack, patched SelfPeggingAsset: the second and third rebase() see
    /// oldD == newD, so the buffer pays the 100-unit loss once. The Exploit's own
    /// `require(buggyBufferDrained == 3 * gap)` then fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("buggy must drain per-call"));
        e.run();
        assertEq(e.buggyBufferDrained(), 0, "no drain recorded");
        assertEq(e.markerAddr(), address(0), "no harm marker minted");

        // The same three permissionless calls, outside the reverting Exploit.
        (SelfPeggingAsset spa, LPTokenDouble poolToken,) = _deployPool(LIVE_BALANCE);
        vm.startPrank(ATTACKER);
        for (uint256 k = 0; k < 3; k++) {
            assertEq(spa.rebase(), 0, "loss rebase returns 0");
        }
        vm.stopPrank();

        assertEq(spa.totalSupply(), LIVE_BALANCE, "totalSupply synced to newD");
        assertEq(spa.balances(0), LIVE_BALANCE, "balances synced");
        assertEq(poolToken.bufferAmount(), INITIAL_BUFFER - 100, "buffer pays the 100 gap once, not 300");
        assertEq(poolToken.bufferBadDebt(), 100, "bad debt booked once");
    }

    /// rebase() still handles both directions: a real loss is covered once, and a
    /// later yield gain is booked as new supply (and first repays the buffer's bad debt).
    function test_patched_rebaseLossThenGain() public {
        (SelfPeggingAsset spa, LPTokenDouble poolToken, MiniToken underlying) = _deployPool(LIVE_BALANCE);

        assertEq(spa.rebase(), 0, "loss rebase");
        assertEq(spa.totalSupply(), 900, "D after loss");
        assertEq(poolToken.bufferAmount(), 900, "buffer after loss");
        assertEq(poolToken.bufferBadDebt(), 100, "bad debt after loss");

        // Yield accrues: the pool's underlying grows by 150.
        underlying.mint(address(spa), 150);
        assertEq(spa.rebase(), 150, "gain booked");
        assertEq(spa.totalSupply(), 1050, "D after gain");
        assertEq(spa.balances(0), 1050, "balances after gain");
        assertEq(poolToken.bufferBadDebt(), 0, "bad debt repaid");
        assertEq(poolToken.bufferAmount(), 1000, "buffer restored");

        // Nothing changed since: another rebase is a no-op.
        assertEq(spa.rebase(), 0, "no-op rebase");
        assertEq(poolToken.bufferAmount(), 1000, "buffer unchanged by no-op");
    }
}
