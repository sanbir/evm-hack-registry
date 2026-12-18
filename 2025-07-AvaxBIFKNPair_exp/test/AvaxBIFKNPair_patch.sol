// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {AvaxBIFKNPairExploit} from "./AvaxBIFKNPair_exp.sol";

// Patch verification for the BIFKN314 (ERC-314) flash-swap LP inflation (Avalanche, Jul 2025).
//
// The fix (patch/fix.diff) is the change the BIFKN314 deployer shipped after the attack:
// contracts/BIFKN314.sol without flashSwap(), the only function that pays assets out and
// then runs caller code before checking repayment. The patched runtime in
// patch/runtime/<address>.hex is the patched BIFKN314Mintable source compiled with the
// on-chain contract's exact settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-07-AvaxBIFKNPair_exp --match-path test/AvaxBIFKNPair_patch.sol -vv

interface IBIFKN314 {
    function addLiquidity(uint256 amountToken, address recipient, uint256 deadline)
        external
        payable
        returns (uint256 liquidity);
    function removeLiquidity(uint256 amount, address recipient, uint256 deadline)
        external
        returns (uint256 nativeAmount, uint256 tokenAmount);
    function swapNativeToToken(uint256 minimumTokensOut, uint256 deadline)
        external
        payable
        returns (uint256[] memory amounts);
    function swapTokenToNative(uint256 tokensSold, uint256 minimumNativeOut, uint256 deadline)
        external
        returns (uint256[] memory amounts);
    function flashSwap(address recipient, uint256 amountNativeOut, uint256 amountTokenOut, bytes calldata data)
        external;
    function getReserves() external view returns (uint256 amountNative, uint256 amountToken);
    function balanceOf(address account) external view returns (uint256);
}

interface ILPToken {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
}

contract AvaxBIFKNPairPatchTest is Test {
    address constant ATTACKER = 0x13459bC2Db6053524881415321667d5E16F5F15C;
    IBIFKN314 constant PAIR = IBIFKN314(0x5B5913EeC2031c9D8383e3afCfd269217E481ce1); // BIFKN314Mintable
    ILPToken constant LP = ILPToken(0xd4C6BA250bFF38218937422d7aCCf55552916558);
    uint256 constant FORK_BLOCK = 66_181_042;
    string constant PATCHED_RUNTIME = "patch/runtime/0x5b5913eec2031c9d8383e3afcfd269217e481ce1.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8551", FORK_BLOCK);
        vm.label(address(PAIR), "BIFKN314 pair");
        vm.label(address(LP), "BIFKN314 LP");
        vm.label(ATTACKER, "attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(PAIR), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's exploit contract, profit forwarded to the attacker EOA. Deployed with CREATE2:
    /// the fork state already has code at the plain CREATE address (CreateCollision, which is
    /// also why the original testExploit fails under this harness). The exploit never checks
    /// its own address or deployer; the pair-token gate only checks tx.origin (see _runExploit).
    function _deployExploit() internal returns (AvaxBIFKNPairExploit exploit) {
        exploit = new AvaxBIFKNPairExploit{salt: keccak256("AvaxBIFKNPair_patch")}(ATTACKER);
    }

    function _runExploit(AvaxBIFKNPairExploit exploit) internal {
        vm.prank(ATTACKER, ATTACKER);
        exploit.execute();
    }

    /// Control: on the original code the dust addLiquidity inside the flash-swap callback
    /// mints a pool-dominating LP position and the attacker walks away with > 90 AVAX.
    function test_vulnerable_exploitDrainsPair() public {
        uint256 attackerBefore = ATTACKER.balance;
        uint256 pairBefore = address(PAIR).balance;
        _runExploit(_deployExploit());
        uint256 gain = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker AVAX profit", gain, 18);
        emit log_named_decimal_uint("vulnerable: pair AVAX before", pairBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair AVAX after", address(PAIR).balance, 18);
        assertGt(gain, 90 ether, "vulnerable pair should pay out > 90 AVAX");
        assertLt(address(PAIR).balance + 90 ether, pairBefore, "pair should lose > 90 AVAX");
    }

    /// Patched: the same attack reverts at the flashSwap call; the pair keeps its AVAX,
    /// its tokens and its LP supply, and the attacker gains nothing.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        AvaxBIFKNPairExploit exploit = _deployExploit();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 pairNativeBefore = address(PAIR).balance;
        uint256 pairTokensBefore = PAIR.balanceOf(address(PAIR));
        uint256 lpSupplyBefore = LP.totalSupply();

        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes(""));
        exploit.execute();

        emit log_named_decimal_uint("patched: attacker AVAX profit", ATTACKER.balance - attackerBefore, 18);
        emit log_named_decimal_uint("patched: pair AVAX", address(PAIR).balance, 18);
        emit log_named_decimal_uint("patched: pair tokens", PAIR.balanceOf(address(PAIR)), 18);
        emit log_named_uint("patched: LP supply", LP.totalSupply());
        assertEq(ATTACKER.balance, attackerBefore, "attacker must not profit");
        assertEq(address(PAIR).balance, pairNativeBefore, "pair keeps its AVAX");
        assertEq(PAIR.balanceOf(address(PAIR)), pairTokensBefore, "pair keeps its tokens");
        assertEq(LP.totalSupply(), lpSupplyBefore, "no LP minted");
        assertEq(LP.balanceOf(address(exploit)), 0, "exploit holds no LP");
    }

    /// Patched: flashSwap is gone for everybody: a direct call reverts and moves nothing.
    function test_patched_flashSwapRemoved() public {
        _applyPatch();
        address user = makeAddr("user");
        uint256 pairNativeBefore = address(PAIR).balance;
        vm.prank(user);
        vm.expectRevert(bytes(""));
        PAIR.flashSwap(user, 1 ether, 0, "");
        assertEq(address(PAIR).balance, pairNativeBefore, "no AVAX left the pair");
        assertEq(user.balance, 0, "user received nothing");
    }

    /// Patched: the AMM still works for an honest user: buy tokens, add liquidity at the
    /// pool ratio, get LP proportional to the deposit, remove it again, sell tokens back.
    function test_patched_liquidityAndSwapsStillWork() public {
        _applyPatch();
        address user = makeAddr("user");
        vm.deal(user, 10 ether);

        uint256 tokens = _buyTokens(user, 1 ether);
        uint256 minted = _addLiquidity(user, 0.5 ether, tokens);
        _removeLiquidity(user, minted, 0.5 ether);
        _sellTokens(user);
    }

    function _buyTokens(address user, uint256 amount) internal returns (uint256 tokens) {
        vm.prank(user, user);
        uint256[] memory bought = PAIR.swapNativeToToken{value: amount}(0, block.timestamp + 1 hours);
        tokens = bought[1];
        emit log_named_decimal_uint("patched: tokens bought for 1 AVAX", tokens, 18);
        assertGt(tokens, 0, "swap native->token pays out tokens");
        assertEq(PAIR.balanceOf(user), tokens, "tokens credited");
    }

    function _addLiquidity(address user, uint256 depositNative, uint256 maxTokens) internal returns (uint256 minted) {
        (uint256 nativeReserve, uint256 tokenReserve) = PAIR.getReserves();
        assertLe((depositNative * tokenReserve) / nativeReserve, maxTokens, "enough tokens for the deposit");
        uint256 expectedLp = (depositNative * LP.totalSupply()) / nativeReserve;

        vm.prank(user, user);
        minted = PAIR.addLiquidity{value: depositNative}(maxTokens, user, block.timestamp + 1 hours);
        emit log_named_uint("patched: LP minted", minted);
        emit log_named_uint("patched: LP expected (deposit * supply / reserve)", expectedLp);
        assertGt(minted, 0, "LP minted");
        assertLe(minted, expectedLp, "LP is never more than the pro-rata share");
        assertApproxEqRel(minted, expectedLp, 1e15, "LP is the pro-rata share (0.1%)");
        assertEq(LP.balanceOf(user), minted, "LP credited");
    }

    function _removeLiquidity(address user, uint256 minted, uint256 depositNative) internal {
        uint256 nativeBefore = user.balance;
        vm.prank(user, user);
        LP.approve(address(PAIR), minted); // removeLiquidity burns the LP with burnFrom
        vm.prank(user, user);
        (uint256 nativeOut, uint256 tokenOut) = PAIR.removeLiquidity(minted, user, block.timestamp + 1 hours);
        emit log_named_decimal_uint("patched: AVAX back from removeLiquidity", nativeOut, 18);
        assertEq(user.balance - nativeBefore, nativeOut, "AVAX returned");
        assertApproxEqRel(nativeOut, depositNative, 1e15, "about the deposit comes back");
        assertLe(nativeOut, depositNative, "never more than deposited");
        assertGt(tokenOut, 0, "tokens returned");
        assertEq(LP.balanceOf(user), 0, "LP burned");
    }

    function _sellTokens(address user) internal {
        uint256 tokens = PAIR.balanceOf(user);
        uint256 nativeBefore = user.balance;
        vm.prank(user, user);
        uint256[] memory sold = PAIR.swapTokenToNative(tokens, 0, block.timestamp + 1 hours);
        emit log_named_decimal_uint("patched: AVAX for selling the tokens back", sold[1], 18);
        assertGt(sold[1], 0, "swap token->native pays out AVAX");
        assertEq(user.balance - nativeBefore, sold[1], "AVAX credited");
        assertEq(PAIR.balanceOf(user), 0, "all tokens sold");
    }
}
