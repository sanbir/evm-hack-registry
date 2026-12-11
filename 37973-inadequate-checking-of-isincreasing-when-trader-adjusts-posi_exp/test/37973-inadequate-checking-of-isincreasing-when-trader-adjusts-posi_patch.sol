// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PerpEngine.isIncreasing()
// returns true when the position is opened or its absolute size grows, so a flip that
// ends larger on the other side is an increase. This is the rule Zaros shipped as
// Position.isNotionalValueIncreasing. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/37973-inadequate-checking-of-isincreasing-when-trader-adjusts-posi.sol";

// Patch verification for finding 37973 (isIncreasing treats a flip through zero as a decrease).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/37973-inadequate-checking-of-isincreasing-when-trader-adjusts-posi_exp.sol.
//
// Run: forge test --offline -vv
contract IsIncreasingPatchTest is Test {
    /// Same attack, patched engine: the flip from long 1 to short 2 is an increase, so the
    /// disabled market rejects it and no LP funds reach the escrow.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Token token = exploit.token();
        Escrow escrow = exploit.escrow();
        PerpEngine engine = exploit.engine();
        assertTrue(engine.isIncreasing(1, 1, -3e18), "flip is an increase");

        vm.expectRevert(bytes("market disabled"));
        exploit.run();

        int256 size = engine.positions(1, 1);
        assertEq(size, 1e18, "long unchanged");
        assertEq(token.balanceOf(address(escrow)), 0, "nothing posted to escrow");
        assertEq(engine.lastRequired(), 0, "no margin check reached");
    }

    function _engine(bool enabled, uint256 margin) internal returns (Token token, Escrow escrow, PerpEngine engine) {
        token = new Token();
        escrow = new Escrow(token);
        engine = new PerpEngine(token, escrow);
        engine.configure(1, enabled, enabled);
        engine.open(address(this), 1, 1, 1e18, margin);
        token.mint(address(engine), 2000 ether);
    }

    /// Reducing and closing still work while the market is disabled, against the lower
    /// maintenance margin: the protection the disabled-market rule exists to keep.
    function test_patched_reduceAndCloseWhileDisabled() public {
        (Token token, Escrow escrow, PerpEngine engine) = _engine(false, 150 ether);

        assertFalse(engine.isIncreasing(1, 1, -0.5e18), "reduce is not an increase");
        engine.fillOrder(address(this), 1, 1, -0.5e18);
        int256 size = engine.positions(1, 1);
        assertEq(size, 0.5e18, "long reduced to 0.5");
        assertEq(engine.lastRequired(), 25 ether, "maintenance margin on 500 notional");

        engine.fillOrder(address(this), 1, 1, -0.5e18);
        size = engine.positions(1, 1);
        assertEq(size, 0, "position closed");
        assertEq(token.balanceOf(address(escrow)), 0, "nothing posted");

        // Same-direction growth is still an increase and still rejected while disabled.
        engine.open(address(this), 1, 1, 1e18, 150 ether);
        vm.expectRevert(bytes("market disabled"));
        engine.fillOrder(address(this), 1, 1, 1e18);
    }

    /// With the market enabled the flip is allowed, but now against the 10% initial margin:
    /// 150 collateral fails the 200 requirement, 250 passes and the short is opened.
    function test_patched_flipWhileEnabledUsesInitialMargin() public {
        (Token token, Escrow escrow, PerpEngine engine) = _engine(true, 150 ether);
        vm.expectRevert(bytes("margin"));
        engine.fillOrder(address(this), 1, 1, -3e18);

        engine.open(address(this), 1, 1, 1e18, 250 ether);
        engine.fillOrder(address(this), 1, 1, -3e18);
        int256 size = engine.positions(1, 1);
        assertEq(size, -2e18, "short of 2");
        assertTrue(engine.lastIncreasing(), "flip recorded as an increase");
        assertEq(engine.lastRequired(), 200 ether, "initial margin on 2000 notional");
        assertEq(token.balanceOf(address(escrow)), 2000 ether, "short posted to escrow");
    }
}
