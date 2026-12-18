// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): startPool() becomes the
// internal _init(address to), which mints the initial strategy tokens to an explicit
// recipient instead of msg.sender. This mirrors Yield's fix: the first mint happens only
// through the governance-gated init(to) -> _init(to) of strategy-v2. The Exploit sends
// the same calldata as before (it reaches the old selector through IStrategyV1, because
// the patched contract no longer has it).
import "../patch/src/test/16983-failure-to-use-the-batched-transaction-flow-may-enable-theft.sol";

/// A Strategy deployed by governance, as in Yield: only governance can initialize it,
/// through the now-internal _init, and it names the recipient of the first mint.
contract GovernedStrategy is Strategy {
    address public immutable governance;

    constructor() {
        governance = msg.sender;
    }

    function init(address to) external {
        require(msg.sender == governance, "not governance");
        _init(to);
    }
}

// Patch verification for finding 16983 (unbatched startPool can be front-run).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/16983-failure-to-use-the-batched-transaction-flow-may-enable-theft_exp.sol.
//
// Run offline: forge test --offline -vv
contract StartPoolFrontRunPatchTest is Test {
    /// Same attack, patched Strategy: the front-run startPool() call hits no function and
    /// reverts, so the attacker gets no strategy tokens and nothing is minted.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        vm.expectRevert(bytes(""));
        exploit.run();

        // run() reverted as a whole: no Strategy was left behind with a mint to the attacker.
        // Replay the same two calls directly to inspect the state after the failed front-run.
        Strategy strategy = new Strategy();
        strategy.seed(100);
        vm.prank(address(0xE7E));
        (bool ok,) = address(strategy).call(abi.encodeWithSignature("startPool()"));
        assertFalse(ok, "front-run startPool() fails");
        assertEq(strategy.strategyBalance(address(0xE7E)), 0, "front-runner got no strategy tokens");
        assertEq(strategy.totalSupply(), 0, "nothing minted");
        assertEq(strategy.baseBalance(), 100, "the LP's base is still in the Strategy");
    }

    /// The honest flow still works: governance initializes the strategy and the first
    /// mint goes to the liquidity provider it names; a front-runner cannot initialize,
    /// and the strategy cannot be initialized twice.
    function test_patched_governanceInitMintsToNamedRecipient() public {
        address lp = address(0xB0B);
        address eve = address(0xE7E);
        GovernedStrategy strategy = new GovernedStrategy();

        vm.prank(lp);
        strategy.seed(100); // the LP preloads base, as in the exploit scenario

        vm.prank(eve);
        vm.expectRevert(bytes("not governance"));
        strategy.init(eve);

        strategy.init(lp);
        assertEq(strategy.strategyBalance(lp), 100, "LP receives the initial mint");
        assertEq(strategy.strategyBalance(address(this)), 0, "governance (the caller) receives nothing");
        assertEq(strategy.strategyBalance(eve), 0, "front-runner receives nothing");
        assertEq(strategy.totalSupply(), 100, "supply equals the preloaded base");

        vm.expectRevert(bytes("already started"));
        strategy.init(lp);
    }
}
