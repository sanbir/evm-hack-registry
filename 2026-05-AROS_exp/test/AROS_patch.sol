// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {AROSAttackImplementation, IAROS, IPancakeRouter} from "./AROS_exp.sol";

// Patch verification for the AROS/USDT pool drain (BSC, May 2026).
//
// AROS runs a phase-1 trading restriction: while `tradingRestricted` is on, AROS may not leave
// the PancakeSwap pair (R1: no buys, no liquidity removal) except through the signed claim flow.
// But the whitelist check came FIRST, so a swap whose recipient `to` was whitelisted skipped R1.
// The attacker bought 99.85% of the pool's AROS with flash-loaned USDT and had the router send it
// to the whitelisted fee recipient, then used two leaked-key claims to empty the pair's AROS side
// and sold back into it for all of the pool's USDT.
//
// The fix (patch/src/contracts/AROS.sol, the R1 part of the v2 implementation AROS deployed after
// the incident): R1 is checked before the whitelist, and only `_inClaim` lets AROS out of lpPair.
//
// The tests etch patch/runtime/<impl>.hex, the runtime build-poc-patch.mjs compiled from the
// verified source (solc 0.8.31, 200 runs, paris) with the UUPS __self immutable carried from
// chain. That is the same bytecode the Playground's Patched mode runs. The bundle has no
// contractSources entry for this implementation; the overlay adds one from the verified source.
//
// Run: _shared/run_poc.sh 2026-05-AROS_exp --match-path test/AROS_patch.sol -vv

contract AROSPatchTest is Test {
    address internal constant ATTACKER = 0x6f548693937039C8C4343E01C5bd42c5986508f5;
    IERC20 internal constant USDT = IERC20(0x55d398326f99059fF775485246999027B3197955);
    IAROS internal constant AROS = IAROS(0xFEC7D27525cC4efDe5b785EEb5E37Df90E9cd1d5);
    address internal constant AROS_IMPL = 0xD948279f89bd3198d9E81f4Bf3A44eA558225c68;
    address internal constant LP = 0x3104d26Ae74B49EEc61675a873b38414329c5edd;
    address internal constant ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    address internal constant FEE_RECEIVER = 0xECbF62c834A09559FFD044A75F4E46e53Df62Eed; // whitelisted
    string internal constant PATCHED_RUNTIME = "patch/runtime/0xd948279f89bd3198d9e81f4bf3a44ea558225c68.hex";

    // The principal claim the attacker submitted, signed by the leaked claimSigner key and bound
    // to the attacker's address (test/AROS_exp.sol, _drainArosPool).
    uint256 internal constant PRINCIPAL_AMOUNT = 199_269_156_103_688_477_492_300;
    uint256 internal constant PRINCIPAL_DEADLINE = 1_780_166_180;
    bytes32 internal constant PRINCIPAL_SIG_R = 0x608ecaa26c203101fd5fde9949d0839f01a18d69cfbc49792c4e2acef9183f6f;
    bytes32 internal constant PRINCIPAL_SIG_S = 0x36b5d160437068014a3cb9a71b54cc558f3b921ee8f1003ae4d89528939952bc;
    uint8 internal constant PRINCIPAL_SIG_V = 27;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 101353584);
        // Same EIP-7702 setup as test/AROS_exp.sol. The fork state already has code at this test
        // contract's first CREATE address, so the implementation is deployed with CREATE2.
        AROSAttackImplementation implementation = new AROSAttackImplementation{salt: bytes32(uint256(0xA905))}();
        vm.etch(ATTACKER, abi.encodePacked(hex"ef0100", address(implementation)));
        vm.setNonceUnsafe(ATTACKER, 27);
        vm.label(ATTACKER, "Attacker");
        vm.label(address(AROS), "AROS");
        vm.label(LP, "AROS/USDT LP");
        vm.label(FEE_RECEIVER, "AROS fee recipient (whitelisted)");
    }

    function _applyPatch() internal {
        vm.etch(AROS_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal {
        vm.prank(ATTACKER, ATTACKER);
        AROSAttackImplementation(payable(ATTACKER)).attack();
    }

    /// A plain buy of 1,000 USDT worth of AROS, delivered to the whitelisted fee recipient.
    function _buyToWhitelistedRecipient() internal returns (address buyer) {
        buyer = makeAddr("buyer");
        deal(address(USDT), buyer, 1_000e18);
        address[] memory path = new address[](2);
        path[0] = address(USDT);
        path[1] = address(AROS);
        vm.startPrank(buyer);
        USDT.approve(ROUTER, type(uint256).max);
        IPancakeRouter(ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            1_000e18, 0, path, FEE_RECEIVER, block.timestamp
        );
        vm.stopPrank();
    }

    /// Control: on the original code the attack drains the pool's USDT.
    function test_vulnerable_lpUsdtDrained() public {
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);
        uint256 lpBefore = USDT.balanceOf(LP);
        _attack();
        uint256 profit = USDT.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: LP USDT before", lpBefore, 18);
        emit log_named_decimal_uint("vulnerable: LP USDT after", USDT.balanceOf(LP), 18);
        assertEq(profit, 295_314_043_814_755_023_404_189, "attacker profit");
        assertEq(USDT.balanceOf(LP), 2_841_360_035_403, "LP USDT left");
    }

    /// The patched contract: the corner buy reverts, so the whole attack reverts and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);
        uint256 lpUsdtBefore = USDT.balanceOf(LP);
        uint256 lpArosBefore = AROS.balanceOf(LP);
        uint256 feeReceiverArosBefore = AROS.balanceOf(FEE_RECEIVER);

        // AROS's R1 revert ("AROS: buy/remove disabled") surfaces through the pair's safe transfer.
        vm.expectRevert(bytes("Pancake: TRANSFER_FAILED"));
        _attack();

        emit log_named_decimal_uint("patched: LP USDT", USDT.balanceOf(LP), 18);
        emit log_named_decimal_uint("patched: LP AROS", AROS.balanceOf(LP), 18);
        assertEq(USDT.balanceOf(ATTACKER), attackerBefore, "attacker USDT unchanged");
        assertEq(USDT.balanceOf(LP), lpUsdtBefore, "LP keeps its USDT");
        assertEq(AROS.balanceOf(LP), lpArosBefore, "LP keeps its AROS");
        assertEq(AROS.balanceOf(FEE_RECEIVER), feeReceiverArosBefore, "no AROS bought out of the pool");
    }

    /// Control for the fix's unit: on the original code a whitelisted recipient can buy from the pool.
    function test_vulnerable_whitelistedRecipientCanBuy() public {
        uint256 before = AROS.balanceOf(FEE_RECEIVER);
        _buyToWhitelistedRecipient();
        assertGt(AROS.balanceOf(FEE_RECEIVER), before, "buy went through R1");
    }

    /// The patch closes exactly that bypass: the same buy now reverts.
    function test_patched_whitelistedRecipientCannotBuy() public {
        _applyPatch();
        address buyer = makeAddr("buyer");
        deal(address(USDT), buyer, 1_000e18);
        address[] memory path = new address[](2);
        path[0] = address(USDT);
        path[1] = address(AROS);
        vm.startPrank(buyer);
        USDT.approve(ROUTER, type(uint256).max);
        vm.expectRevert(bytes("Pancake: TRANSFER_FAILED"));
        IPancakeRouter(ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            1_000e18, 0, path, FEE_RECEIVER, block.timestamp
        );
        vm.stopPrank();
    }

    /// The patched token still serves its users: a signed claim pays out of lpPair (the `_inClaim`
    /// path still bypasses R1) and the claimant can sell the AROS back into the pool.
    function test_patched_claimAndSellStillWork() public {
        _applyPatch();
        uint256 lpArosBefore = AROS.balanceOf(LP);

        vm.prank(ATTACKER, ATTACKER);
        AROS.claimPrincipal(
            1, 3, PRINCIPAL_AMOUNT, PRINCIPAL_DEADLINE, abi.encodePacked(PRINCIPAL_SIG_R, PRINCIPAL_SIG_S, PRINCIPAL_SIG_V)
        );
        assertEq(AROS.balanceOf(ATTACKER), PRINCIPAL_AMOUNT, "claimant received the signed amount");
        assertEq(AROS.balanceOf(LP), lpArosBefore - PRINCIPAL_AMOUNT, "paid out of lpPair");

        uint256 usdtBefore = USDT.balanceOf(ATTACKER);
        address[] memory path = new address[](2);
        path[0] = address(AROS);
        path[1] = address(USDT);
        vm.startPrank(ATTACKER, ATTACKER);
        AROS.approve(ROUTER, type(uint256).max);
        IPancakeRouter(ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            PRINCIPAL_AMOUNT, 0, path, ATTACKER, block.timestamp
        );
        vm.stopPrank();
        uint256 got = USDT.balanceOf(ATTACKER) - usdtBefore;
        emit log_named_decimal_uint("patched: USDT for selling the claimed AROS", got, 18);
        assertGt(got, 0, "sell into the pool works");
        assertEq(AROS.balanceOf(ATTACKER), 0, "all claimed AROS sold");
    }
}
