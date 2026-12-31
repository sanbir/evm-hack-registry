// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-TheCryptSpace.sol";

// Patch verification for the TheCryptSpace forced-dividend-payout incident (BNB Chain, 2026-12-16).
//
// The fix (patch/fix.diff): distributeDividend() no longer swaps a holder's pending BNB to ALU when
// the ALU/WBNB pair has already traded in the current block (the pair's blockTimestampLast equals
// block.timestamp). In that case it pays the same BNB to the holder as WBNB, at full value. The swap
// only runs as the first trade on the pair in a block, at a price nobody could move inside the
// transaction.
//
// patch/runtime/<address>.hex is the patched source compiled with the on-chain distributor's exact
// settings (solc 0.8.7, optimizer off; the original source reproduces the deployed bytecode, so the
// patched runtime differs only by the fix). crypto-training's scripts/build-poc-patch.mjs builds it,
// and it is the same code the EVM Playground runs in "Patched" mode. vm.etch replaces only the code,
// so the distributor's storage (shares, dividends per share) and its BNB are preserved.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-TheCryptSpace_exp --match-path test/TheCryptSpace_patch.sol -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
}

interface IDistributor {
    function getUnpaidEarnings(address shareholder) external view returns (uint256);
    function claimDividend() external;
    function shares(address) external view returns (uint256 amount, uint256 totalExcluded, uint256 totalRealised);
}

interface IRouter {
    function getAmountsOut(uint256 amountIn, address[] calldata path) external view returns (uint256[] memory);
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory);
}

// The 60 holders exactly as the Playground exploit passes them.
contract HolderList is Exploit {
    function list() external pure returns (address[] memory) {
        return _holders();
    }
}

contract TheCryptSpace_patch is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x4c89ab774cd0bc95afb0d9abc641a2e13f211046.hex";

    address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
    address constant DISTRIBUTOR = 0x4C89aB774cD0bc95AfB0d9ABc641A2E13f211046;
    address constant CRYPT_PAIR = 0xA6F4d0383d8eDd48Fbea6FeCB09BA6fd9B85DFa9;
    IToken constant WBNB = IToken(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    IToken constant ALU = IToken(0x8263CD1601FE73C066bf49cc09841f35348e3be0);
    IToken constant CRYPT = IToken(0x9C0C8156b268A4432191A282BdF4287019526cCe);
    IRouter constant ROUTER = IRouter(0x10ED43C718714eb63d5aA57B78B54704E256024E);

    uint256 constant PENDING = 1_670_600_383_560_132_725; // the 60 holders' pending dividends, in BNB

    address[] holders;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 139_750_026);
        holders = new HolderList().list();
        vm.label(DISTRIBUTOR, "TheCryptSpaceDividendDistributor");
        vm.label(address(WBNB), "WBNB");
        vm.label(address(ALU), "ALU");
        vm.label(address(CRYPT), "CRYPT");
        vm.label(address(ROUTER), "PancakeSwap V2 Router");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(DISTRIBUTOR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _sum(IToken token) internal view returns (uint256 total) {
        for (uint256 i = 0; i < holders.length; i++) {
            total += token.balanceOf(holders[i]);
        }
    }

    function _pending() internal view returns (uint256 total) {
        for (uint256 i = 0; i < holders.length; i++) {
            total += IDistributor(DISTRIBUTOR).getUnpaidEarnings(holders[i]);
        }
    }

    function _path(address from, address to) internal pure returns (address[] memory path) {
        path = new address[](2);
        path[0] = from;
        path[1] = to;
    }

    function _fairAlu(uint256 bnb) internal view returns (uint256) {
        return ROUTER.getAmountsOut(bnb, _path(address(WBNB), address(ALU)))[1];
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-TheCryptSpace.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original distributor the 60 forced payouts buy ALU at the inflated price
    /// and the attacker keeps 0.889746247966638010 WBNB.
    function test_vulnerable_forcedPayoutsAtInflatedPrice() public {
        uint256 distributorBnb = DISTRIBUTOR.balance;
        uint256 aluBefore = _sum(ALU);
        uint256 fairAlu = _fairAlu(PENDING);
        uint256 attackerBefore = WBNB.balanceOf(ATTACKER);
        assertEq(_pending(), PENDING, "pending dividends at the fork block");

        Exploit exploit = new Exploit();
        exploit.run();

        uint256 aluGot = _sum(ALU) - aluBefore;
        uint256 profit = WBNB.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: ALU the 1.6706 BNB buys before the attack", fairAlu, 18);
        emit log_named_decimal_uint("vulnerable: ALU the 60 holders received", aluGot, 18);
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        assertEq(distributorBnb - DISTRIBUTOR.balance, PENDING, "the holders' BNB was swapped");
        assertLt(aluGot * 10, fairAlu, "holders got less than a tenth of the fair ALU");
        assertEq(profit, 889_746_247_966_638_010, "attacker profit");
    }

    /// Patched distributor: the same exploit reverts (the flash loan cannot be repaid) and the
    /// holders' dividends are untouched.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 distributorBnb = DISTRIBUTOR.balance;
        uint256 aluBefore = _sum(ALU);
        uint256 attackerBefore = WBNB.balanceOf(ATTACKER);

        Exploit exploit = new Exploit();
        // No payout is swapped at the inflated price, so the buy-and-sell round trip only pays
        // swap fees and the WBNB repayment of the flash loan fails (WBNB reverts without a reason).
        vm.expectRevert(bytes(""));
        exploit.run();

        emit log_named_decimal_uint("patched: attacker WBNB profit", WBNB.balanceOf(ATTACKER) - attackerBefore, 18);
        emit log_named_decimal_uint("patched: holders' pending dividends (BNB)", _pending(), 18);
        assertEq(WBNB.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(DISTRIBUTOR.balance, distributorBnb, "distributor keeps the holders' BNB");
        assertEq(_pending(), PENDING, "pending dividends untouched");
        assertEq(_sum(ALU), aluBefore, "no ALU was bought for the holders at the inflated price");
    }

    /// The same three steps with the attacker's own 370 WBNB instead of a flash loan, so nothing
    /// has to be repaid and the transaction does not revert. On the patched distributor every
    /// forced payout hands the holder their BNB as WBNB at full value, no ALU is bought at the
    /// inflated price, each share is still updated, and the round trip loses WBNB.
    function test_patched_forcedPayoutsPayFullValue() public {
        _applyPatch();
        uint256 distributorBnb = DISTRIBUTOR.balance;
        uint256 aluBefore = _sum(ALU);
        uint256 wbnbBefore = _sum(WBNB);

        uint256 capital = 370 ether;
        deal(address(WBNB), address(this), capital); // Cheat-OK: own capital instead of the flash loan
        WBNB.approve(address(ROUTER), type(uint256).max);
        ALU.approve(address(ROUTER), type(uint256).max);

        // 1. Pump ALU/WBNB about 10x.
        ROUTER.swapExactTokensForTokens(capital, 0, _path(address(WBNB), address(ALU)), address(this), block.timestamp);
        // 2. Force the 60 payouts with zero-amount transfers.
        for (uint256 i = 0; i < holders.length; i++) {
            CRYPT.transferFrom(holders[i], CRYPT_PAIR, 0);
        }
        // 3. Sell the ALU back.
        ROUTER.swapExactTokensForTokens(
            ALU.balanceOf(address(this)), 0, _path(address(ALU), address(WBNB)), address(this), block.timestamp
        );

        uint256 wbnbGot = _sum(WBNB) - wbnbBefore;
        uint256 left = WBNB.balanceOf(address(this));
        emit log_named_decimal_uint("patched: WBNB the 60 holders received", wbnbGot, 18);
        emit log_named_decimal_uint("patched: ALU the 60 holders received", _sum(ALU) - aluBefore, 18);
        emit log_named_decimal_uint("patched: attacker WBNB in", capital, 18);
        emit log_named_decimal_uint("patched: attacker WBNB out", left, 18);
        assertEq(wbnbGot, PENDING, "holders received their whole dividend, as WBNB");
        assertEq(_sum(ALU), aluBefore, "nothing was swapped at the inflated price");
        assertEq(distributorBnb - DISTRIBUTOR.balance, PENDING, "exactly the pending dividends left the distributor");
        assertEq(_pending(), 0, "the dividends are paid");
        assertLt(left, capital, "the round trip loses WBNB");
        // setShare() did not revert, so every holder's share still equals their CRYPT balance.
        for (uint256 i = 0; i < holders.length; i++) {
            (uint256 share,,) = IDistributor(DISTRIBUTOR).shares(holders[i]);
            assertEq(share, CRYPT.balanceOf(holders[i]), "share updated");
        }
    }

    /// Honest use: a holder claiming when the pair has not traded in this block is still paid in
    /// ALU, at exactly the pair's price. A second payout in the same block comes after a trade on
    /// the pair (the first payout's own swap), so it is paid as WBNB. In a later block payouts are
    /// swapped to ALU again.
    function test_patched_honestClaimStillPaysALU() public {
        _applyPatch();
        address first = holders[0];
        address second = holders[1];
        address third = holders[2];

        // First payout of the block: swapped to ALU at the pair's price.
        uint256 pendingFirst = IDistributor(DISTRIBUTOR).getUnpaidEarnings(first);
        uint256 quoteFirst = _fairAlu(pendingFirst);
        uint256 aluFirst = ALU.balanceOf(first);
        vm.prank(first);
        IDistributor(DISTRIBUTOR).claimDividend();
        emit log_named_decimal_uint("patched: honest claim, pending BNB", pendingFirst, 18);
        emit log_named_decimal_uint("patched: honest claim, ALU received", ALU.balanceOf(first) - aluFirst, 18);
        assertGt(pendingFirst, 0);
        assertEq(ALU.balanceOf(first) - aluFirst, quoteFirst, "paid in ALU at the pair's price");
        assertEq(IDistributor(DISTRIBUTOR).getUnpaidEarnings(first), 0);

        // Second payout in the same block: the pair has traded, so the holder gets WBNB.
        uint256 pendingSecond = IDistributor(DISTRIBUTOR).getUnpaidEarnings(second);
        uint256 aluSecond = ALU.balanceOf(second);
        uint256 wbnbSecond = WBNB.balanceOf(second);
        vm.prank(second);
        IDistributor(DISTRIBUTOR).claimDividend();
        emit log_named_decimal_uint("patched: same-block claim, WBNB received", WBNB.balanceOf(second) - wbnbSecond, 18);
        assertGt(pendingSecond, 0);
        assertEq(WBNB.balanceOf(second) - wbnbSecond, pendingSecond, "paid the full dividend as WBNB");
        assertEq(ALU.balanceOf(second), aluSecond, "not swapped");
        assertEq(IDistributor(DISTRIBUTOR).getUnpaidEarnings(second), 0);

        // A later block: swapped to ALU again.
        vm.roll(block.number + 4);
        vm.warp(block.timestamp + 3);
        uint256 pendingThird = IDistributor(DISTRIBUTOR).getUnpaidEarnings(third);
        uint256 quoteThird = _fairAlu(pendingThird);
        uint256 aluThird = ALU.balanceOf(third);
        vm.prank(third);
        IDistributor(DISTRIBUTOR).claimDividend();
        emit log_named_decimal_uint("patched: next-block claim, ALU received", ALU.balanceOf(third) - aluThird, 18);
        assertGt(pendingThird, 0);
        assertEq(ALU.balanceOf(third) - aluThird, quoteThird, "paid in ALU again in a later block");
    }
}
