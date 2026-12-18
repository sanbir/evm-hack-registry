// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import {X100SenateExploiter, IERC20Like} from "./X100Senate_exp.sol";

// Patch verification for the X100 Senate governance capture (Oct 2026).
//
// The fix (patch/fix.diff): Senate.execute() requires EXECUTION_DELAY (1 day) to have passed
// since the proposal was created. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/...) compiled with the on-chain contract's exact compiler settings,
// immutables carried over; it is built by crypto-training's scripts/build-poc-patch.mjs and is
// the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-10-X100Senate_exp --match-path test/X100Senate_patch.sol -vv

interface ISenatePatched {
    function proposalCount() external view returns (uint256);
    function votingPeriod() external view returns (uint256);
    function setVotingPeriod(uint256 period) external;
    function propose(bytes calldata data, string calldata description) external returns (uint256);
    function vote(uint256 id, bool support) external;
    function execute(uint256 id) external;
    function totalFrozen() external view returns (uint256);
    function freeze(uint8 tier, uint256 amount, address referrer) external returns (uint256);
    function applyForSenate() external;
    function isSenator(address account) external view returns (bool);
}

contract X100SenatePatchTest is Test {
    address internal constant SENATE = 0x79F35A33FE2813414851c4Ae8daeacD14d822A46;
    IERC20Like internal constant X = IERC20Like(0x100A2C7F45Fd48e217fdcE72e658dc78Fd43A100);
    IERC20Like internal constant USDT = IERC20Like(0xdAC17F958D2ee523a2206206994597C13D831ec7);
    address internal constant ATTACKER_EOA = 0x7ec2afdF3eC5964899894f8D58afa95cbB8FfD63;

    uint256 internal constant TREASURY_DUMP = 400_000e6;
    uint256 internal constant EXECUTION_DELAY = 1 days;
    string constant PATCHED_RUNTIME = "patch/runtime/0x79f35a33fe2813414851c4ae8daeacd14d822a46.hex";

    // Mirrors the patched Senate's new error.
    error ExecutionTooEarly(uint256 id, uint256 executableAt);

    function setUp() public {
        // Same fork and warp as test/X100Senate_exp.sol.
        vm.createSelectFork("http://127.0.0.1:8545", 26263021);
        vm.warp(1792851107);
        vm.label(SENATE, "X100 Senate");
    }

    function _applyPatch() internal {
        vm.etch(SENATE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the same-transaction capture sells 400,000 treasury X and
    /// nets the attacker ~4.75M USDT.
    function test_vulnerable_treasuryDrained() public {
        uint256 treasuryXBefore = X.balanceOf(SENATE);
        uint256 usdtBefore = USDT.balanceOf(ATTACKER_EOA);

        X100SenateExploiter exploiter = new X100SenateExploiter(ATTACKER_EOA);
        exploiter.run();

        uint256 gained = USDT.balanceOf(ATTACKER_EOA) - usdtBefore;
        emit log_named_decimal_uint("vulnerable: attacker net USDT", gained, 6);
        emit log_named_decimal_uint("vulnerable: treasury X before", treasuryXBefore, 6);
        emit log_named_decimal_uint("vulnerable: treasury X after", X.balanceOf(SENATE), 6);
        assertGt(gained, 4_700_000e6, "attacker should net ~4.75M USDT");
        // The two senators' 38,000.000002 X stake + 200 X fees came in; the 400,000 X dump went out.
        assertEq(X.balanceOf(SENATE), treasuryXBefore + 38_200e6 + 2 - TREASURY_DUMP, "treasury X sold");
    }

    /// The patched contract: the same attack reverts at execute(); nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 treasuryXBefore = X.balanceOf(SENATE);
        uint256 treasuryUsdtBefore = USDT.balanceOf(SENATE);
        uint256 usdtBefore = USDT.balanceOf(ATTACKER_EOA);
        uint256 id = ISenatePatched(SENATE).proposalCount() + 1;

        X100SenateExploiter exploiter = new X100SenateExploiter(ATTACKER_EOA);
        vm.expectRevert(abi.encodeWithSelector(ExecutionTooEarly.selector, id, block.timestamp + EXECUTION_DELAY));
        exploiter.run();

        emit log_named_uint("patched: proposal id that could not execute", id);
        emit log_named_decimal_uint("patched: attacker USDT gained", USDT.balanceOf(ATTACKER_EOA) - usdtBefore, 6);
        emit log_named_decimal_uint("patched: treasury X after", X.balanceOf(SENATE), 6);
        assertEq(USDT.balanceOf(ATTACKER_EOA), usdtBefore, "attacker gains nothing");
        assertEq(X.balanceOf(SENATE), treasuryXBefore, "treasury keeps all its X");
        assertEq(USDT.balanceOf(SENATE), treasuryUsdtBefore, "treasury USDT unchanged");
        assertEq(ISenatePatched(SENATE).proposalCount(), id - 1, "the proposal itself was rolled back");
    }

    /// The patch keeps governance working: two stakers freeze X and take seats, pass a proposal,
    /// it cannot run at once, and it executes normally once the one-day delay has passed (inside
    /// the voting window). (Fresh stakers are used because the sparse fork dump does not hold the
    /// incumbents' full seat records.)
    function test_patched_proposalExecutesAfterDelay() public {
        _applyPatch();
        ISenatePatched senate = ISenatePatched(SENATE);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        _takeSeat(alice);
        _takeSeat(bob);
        assertTrue(senate.isSenator(alice) && senate.isSenator(bob), "both stakers seated");

        uint256 oldPeriod = senate.votingPeriod();
        uint256 newPeriod = oldPeriod + 1 days;
        bytes memory data = abi.encodeCall(ISenatePatched.setVotingPeriod, (newPeriod));

        vm.prank(alice);
        uint256 id = senate.propose(data, "extend voting period");
        vm.prank(bob);
        senate.vote(id, true);

        uint256 executableAt = block.timestamp + EXECUTION_DELAY;
        vm.expectRevert(abi.encodeWithSelector(ExecutionTooEarly.selector, id, executableAt));
        senate.execute(id);

        vm.warp(executableAt);
        senate.execute(id);
        emit log_named_uint("patched: voting period before", oldPeriod);
        emit log_named_uint("patched: voting period after delayed execute", senate.votingPeriod());
        assertEq(senate.votingPeriod(), newPeriod, "passed proposal executes after the delay");
    }

    function _takeSeat(address who) internal {
        uint256 stake = 19_000e6 + 1; // the same stake per seat the attack used
        uint256 fee = 100e6; // candidacy fee, 100 X
        deal(address(X), who, stake + fee);
        vm.startPrank(who);
        X.approve(SENATE, stake + fee);
        ISenatePatched(SENATE).freeze(0, stake, address(0));
        ISenatePatched(SENATE).applyForSenate();
        vm.stopPrank();
    }
}
