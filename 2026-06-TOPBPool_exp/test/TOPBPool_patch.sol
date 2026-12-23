// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {
    TopBPoolDrain,
    IERC20Like,
    ITokenManager,
    IVoting,
    IBPool,
    ATTACKER,
    ATTACK_CONTRACT,
    TOP,
    WETH,
    BPOOL,
    TOKEN_MANAGER,
    VOTING
} from "./TOPBPool_exp.sol";

// Patch verification for the TOP (Token of Power) Aragon governance self-mint (Jun 2026).
//
// The fix (patch/fix.diff): Voting._canExecute() no longer has the "Voting is already
// decided" early return. An open vote can no longer execute, so vote(id, true, true)
// only records the YES; the script (the 10B TOP mint) can run only after the 30-day
// voteTime has ended. The patched runtime in patch/runtime/<address>.hex is the patched
// Voting.sol compiled with the on-chain implementation's exact settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode. It is etched over the Voting implementation behind the proxy.
//
// Run offline: _shared/run_poc.sh 2026-06-TOPBPool_exp --match-path test/TOPBPool_patch.sol -vv

interface IVotingView {
    function getVote(uint256 voteId)
        external
        view
        returns (
            bool open,
            bool executed,
            uint64 startDate,
            uint64 snapshotBlock,
            uint64 supportRequired,
            uint64 minAcceptQuorum,
            uint256 yea,
            uint256 nay,
            uint256 votingPower,
            bytes memory script
        );
    function canExecute(uint256 voteId) external view returns (bool);
    function executeVote(uint256 voteId) external;
    function voteTime() external view returns (uint64);
}

interface ITotalSupply {
    function totalSupply() external view returns (uint256);
}

address constant VOTING_IMPL = 0xb935C3D80229d5D92f3761b17Cd81dC2610e3a45;

// The attacker bought its 8,192.000001 TOP stake from this pool one block before the
// attack (tx 0xdf4dad0b05fdfca6c6f400c509805d4c937ab407243f6832b2a72a19940f56e1: the EOA
// created the attack contract with 662.9 ETH, which paid 662.855 WETH for the TOP).
// The stake is the attacker's own capital: selling it back is worth ~654 WETH at the
// attack block with or without any vote. So the profit the tests (and the EVM
// Playground) measure is taken AFTER cashing that stake out first.
//
// KEEP_TOP is kept back so the attack contract can still open a vote: TokenManager.canForward()
// requires a non-zero CURRENT TOP balance (and BPool rejects a sale much smaller than
// 0.0001 TOP with ERR_MATH_APPROX, so the patched run can still sell what is left). The vote itself counts the 8,192.000001 TOP
// snapshot at block.number - 1, which the sale (made in the attack block) does not change.
uint256 constant KEEP_TOP = 1e14; // 0.0001 TOP

/// Unrecorded harness step: steps 3-4 of TopBPoolDrain.drain() with no governance call.
/// It sells the TOP the address already held (all but KEEP_TOP) into the pool and sends
/// all of the contract's WETH (the sale plus its ~0.045 WETH dust) to the attacker EOA.
contract CashOutStake {
    function drain() external {
        IERC20Like(TOP).approve(BPOOL, type(uint256).max);
        while (IERC20Like(TOP).balanceOf(address(this)) > KEEP_TOP) {
            uint256 topBalance = IERC20Like(TOP).balanceOf(address(this));
            uint256 amountIn = IBPool(BPOOL).getBalance(TOP) / 2;
            if (amountIn > topBalance - KEEP_TOP) amountIn = topBalance - KEEP_TOP;

            IBPool(BPOOL).swapExactAmountIn(TOP, amountIn, WETH, 0, type(uint256).max);
            require(IERC20Like(TOP).balanceOf(address(this)) < topBalance, "TOP balance did not decrease");
        }
        // MiniMe approve() reverts when changing a non-zero allowance, so clear it for drain().
        IERC20Like(TOP).approve(BPOOL, 0);
        uint256 wethBalance = IERC20Like(WETH).balanceOf(address(this));
        IERC20Like(WETH).transfer(ATTACKER, wethBalance);
    }
}

contract TOPBPoolPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xb935c3d80229d5d92f3761b17cd81dc2610e3a45.hex";

    function setUp() public {
        uint256 forkBlock = 25_279_891;
        vm.createSelectFork("http://127.0.0.1:8545", forkBlock);
        vm.roll(forkBlock + 1); // same as the PoC: the vote snapshots block.number - 1
        vm.label(ATTACKER, "Attacker");
        vm.label(ATTACK_CONTRACT, "Attack Contract");
        vm.label(TOP, "TOP");
        vm.label(WETH, "WETH");
        vm.label(BPOOL, "Balancer TOP/WETH BPool");
        vm.label(TOKEN_MANAGER, "TOP TokenManager Proxy");
        vm.label(VOTING, "TOP Voting Proxy");
        vm.label(VOTING_IMPL, "Voting implementation");
    }

    function _applyPatch() internal {
        vm.etch(VOTING_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Harness step, same as the EVM Playground's unrecorded setup: sell the stake the address
    /// already held (CashOutStake) and send the WETH to the attacker. Returns the WETH sent.
    function _cashOutStake() internal returns (uint256 stakeWeth) {
        uint256 before = IERC20Like(WETH).balanceOf(ATTACKER);
        vm.etch(ATTACK_CONTRACT, type(CashOutStake).runtimeCode);
        vm.prank(ATTACKER);
        CashOutStake(ATTACK_CONTRACT).drain();
        stakeWeth = IERC20Like(WETH).balanceOf(ATTACKER) - before;
    }

    /// The PoC's attack, unchanged: TopBPoolDrain's runtime at the historical address, drain() as the attacker.
    /// Its profit is measured from after the stake was cashed out, so it is what the attack adds.
    function _attack() internal returns (uint256 profit) {
        uint256 before = IERC20Like(WETH).balanceOf(ATTACKER);
        vm.etch(ATTACK_CONTRACT, type(TopBPoolDrain).runtimeCode);
        vm.prank(ATTACKER);
        TopBPoolDrain(ATTACK_CONTRACT).drain();
        profit = IERC20Like(WETH).balanceOf(ATTACKER) - before;
    }

    function _mintVoteScript(address receiver, uint256 amount) internal pure returns (bytes memory) {
        bytes memory mintCall = abi.encodeWithSelector(ITokenManager.mint.selector, receiver, amount);
        bytes memory mintScript = abi.encodePacked(uint32(1), TOKEN_MANAGER, uint32(mintCall.length), mintCall);
        bytes memory newVoteCall = abi.encodeWithSelector(IVoting.newVote.selector, mintScript, "honest mint", false, false);
        return abi.encodePacked(uint32(1), VOTING, uint32(newVoteCall.length), newVoteCall);
    }

    /// Control: on the original Voting the vote passes and executes in the same transaction,
    /// 10B TOP is minted and the pool's remaining WETH is drained to dust.
    function test_vulnerable_selfMintDrainsPool() public {
        uint256 supplyBefore = ITotalSupply(TOP).totalSupply();
        uint256 poolWethBefore = IERC20Like(WETH).balanceOf(BPOOL);

        uint256 stakeWeth = _cashOutStake();
        uint256 poolWethAtAttack = IERC20Like(WETH).balanceOf(BPOOL);
        uint256 profit = _attack();

        uint256 poolWethAfter = IERC20Like(WETH).balanceOf(BPOOL);
        emit log_named_decimal_uint("vulnerable: WETH from cashing out the held stake", stakeWeth, 18);
        emit log_named_decimal_uint("vulnerable: TOP minted", ITotalSupply(TOP).totalSupply() - supplyBefore, 18);
        emit log_named_decimal_uint("vulnerable: attacker WETH profit (net of the stake)", profit, 18);
        emit log_named_decimal_uint("vulnerable: stake + profit (the attack tx's gross)", stakeWeth + profit, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH before", poolWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH at the attack call", poolWethAtAttack, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH after", poolWethAfter, 18);
        assertEq(ITotalSupply(TOP).totalSupply() - supplyBefore, 10_000_000_000 ether, "10B TOP minted");
        assertEq(profit, poolWethAtAttack - poolWethAfter, "the attacker takes the pool's remaining WETH");
        assertGt(profit, 290 ether, "net gain over the held stake ~290.24 WETH");
        assertGt(stakeWeth + profit, 944 ether, "stake + profit ~ the attack tx's 944.24 WETH gross");
        assertLt(poolWethAfter, poolWethBefore / 1_000_000_000, "pool drained to dust");
    }

    /// Patched: the same attack mints nothing. After the stake is cashed out the contract has only
    /// KEEP_TOP left to sell, so the attacker's result is the value of that 0.0001 TOP.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = ITotalSupply(TOP).totalSupply();
        uint256 poolWethBefore = IERC20Like(WETH).balanceOf(BPOOL);

        uint256 stakeWeth = _cashOutStake();
        uint256 poolWethAtAttack = IERC20Like(WETH).balanceOf(BPOOL);

        // What the KEEP_TOP dust alone sells for at this point, with no vote.
        uint256 snap = vm.snapshotState();
        vm.startPrank(ATTACK_CONTRACT);
        IERC20Like(TOP).approve(BPOOL, KEEP_TOP);
        (uint256 keepWeth,) = IBPool(BPOOL).swapExactAmountIn(TOP, KEEP_TOP, WETH, 0, type(uint256).max);
        vm.stopPrank();
        vm.revertToState(snap);

        uint256 profit = _attack();
        uint256 poolWethAfter = IERC20Like(WETH).balanceOf(BPOOL);

        (bool open, bool executed,,,,, uint256 yea,,,) = IVotingView(VOTING).getVote(0);
        emit log_named_decimal_uint("patched: WETH from cashing out the held stake", stakeWeth, 18);
        emit log_named_decimal_uint("patched: yea recorded on vote 0", yea, 18);
        emit log_named_decimal_uint("patched: TOP minted", ITotalSupply(TOP).totalSupply() - supplyBefore, 18);
        emit log_named_decimal_uint("patched: attacker WETH profit (net of the stake)", profit, 18);
        emit log_named_uint("patched: attacker WETH profit (wei)", profit);
        emit log_named_uint("baseline: WETH (wei) from selling the KEEP_TOP dust, no vote", keepWeth);
        emit log_named_decimal_uint("patched: pool WETH before", poolWethBefore, 18);
        emit log_named_decimal_uint("patched: pool WETH after", poolWethAfter, 18);

        assertTrue(open, "vote 0 stays open");
        assertFalse(executed, "vote 0 did not execute");
        assertEq(yea, 8_192_000_001 * 1e12, "the 8,192.000001 TOP snapshot stake is recorded as YES");
        assertFalse(IVotingView(VOTING).canExecute(0), "an open vote cannot execute");
        assertEq(ITotalSupply(TOP).totalSupply(), supplyBefore, "no TOP minted");
        assertEq(profit, keepWeth, "the attack only sells the 0.0001 TOP left in the contract");
        assertLt(profit, 1e13, "attacker result under 0.00001 WETH");
        assertEq(poolWethAfter, poolWethAtAttack - profit, "pool keeps its WETH");
        assertGt(poolWethAfter, 290 ether, "pool keeps the ~290 WETH the mint would have taken");
    }

    /// The patch keeps governance working: a passed vote executes once its voting period has ended.
    function test_patched_voteExecutesAfterVotingPeriod() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 supplyBefore = ITotalSupply(TOP).totalSupply();

        // A TOP holder proposes minting 100 TOP to alice and votes for it.
        vm.prank(ATTACK_CONTRACT);
        ITokenManager(TOKEN_MANAGER).forward(_mintVoteScript(alice, 100 ether));
        vm.prank(ATTACK_CONTRACT);
        IVoting(VOTING).vote(0, true, true);

        (bool open, bool executed,,,,, uint256 yea,, uint256 votingPower,) = IVotingView(VOTING).getVote(0);
        assertTrue(open, "vote open");
        assertFalse(executed, "not executed while open");
        assertGt(yea * 2, votingPower, "yea already above 50% of the snapshot");
        assertEq(IERC20Like(TOP).balanceOf(alice), 0, "nothing minted yet");

        vm.expectRevert(bytes("VOTING_CAN_NOT_EXECUTE"));
        IVotingView(VOTING).executeVote(0);

        // After the voting period anyone can execute it.
        vm.warp(block.timestamp + IVotingView(VOTING).voteTime());
        assertTrue(IVotingView(VOTING).canExecute(0), "executable after voteTime");
        IVotingView(VOTING).executeVote(0);

        (, executed,,,,,,,,) = IVotingView(VOTING).getVote(0);
        assertTrue(executed, "executed");
        assertEq(IERC20Like(TOP).balanceOf(alice), 100 ether, "alice received the minted TOP");
        assertEq(ITotalSupply(TOP).totalSupply(), supplyBefore + 100 ether, "supply grew by the voted amount");
    }
}
