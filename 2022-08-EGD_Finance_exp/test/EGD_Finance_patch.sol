// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
// Reuses the DeFiHackLabs attack unchanged: `Exploit` (stake + flash-loan harvest), the
// EGD_Finance interface and the pool/token constants all come from the original PoC.
import {Exploit, IEGD_Finance, EGD_Finance, EGD_USDT_LPPool, pancakeRouter, usdt, egd} from "./EGD_Finance_exp.sol";
import "./../interface.sol";

// Patch verification for EGD Finance (BSC, Aug 2022): flash-loan manipulation of the
// spot price that sizes EGD reward payouts.
//
// The fix (patch/fix.diff), in the EGD_Finance logic contract:
//   - getEGDPrice() prices EGD from the pair's settled getReserves() instead of its live
//     balanceOf (a flash swap empties the pair's balance but not its reserves);
//   - claimAllReward() reverts with "price moved this block" when the pair's reserves
//     were last written in the current block (no same-transaction swap can set the price).
// The patched runtime in patch/runtime/<address>.hex is the patched source compiled with
// the on-chain contract's exact settings (solc 0.8.4, optimizer 200 runs), built by
// crypto-training's scripts/build-poc-patch.mjs: the same bytes the EVM Playground runs in
// "Patched" mode. It is etched over the logic contract the EGD_Finance proxy delegatecalls.
//
// Run offline: _shared/run_poc.sh 2022-08-EGD_Finance_exp --match-path test/EGD_Finance_patch.sol -vv

interface IEGDFinanceView {
    function userInfo(address)
        external
        view
        returns (
            uint256 totalAmount,
            uint256 totalClaimed,
            address invitor,
            bool isRefer,
            uint256 refer,
            uint256 referReward
        );
    function userSlot(address, uint256)
        external
        view
        returns (
            uint256 totalQuota,
            uint256 stakeTime,
            uint256 leftQuota,
            uint256 claimTime,
            uint256 rates,
            uint256 claimedQuota
        );
    function checkUserStakeList(address) external view returns (uint256[] memory);
}

contract EGDFinancePatchTest is Test {
    address constant LOGIC = 0x93c175439726797DcEe24D08e4ac9164E88e7Aee;
    string constant PATCHED_RUNTIME = "patch/runtime/0x93c175439726797dcee24d08e4ac9164e88e7aee.hex";
    address constant INVITOR = 0x659b136c49Da3D9ac48682D02F7BD8806184e218; // same invitor as the PoC
    uint256 constant ATTACK_TIME = 1_659_914_146; // the PoC's vm.warp before harvest()

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 20_245_522);
        vm.label(EGD_Finance, "EGD_Finance");
        vm.label(LOGIC, "EGD_Finance logic");
        vm.label(address(EGD_USDT_LPPool), "EGD_USDT_LPPool");
        vm.label(usdt, "USDT");
        vm.label(egd, "EGD");
    }

    function _applyPatch() internal {
        vm.etch(LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's exploit contract. Deployed with CREATE2: the snapshot already has code at this
    /// test contract's first CREATE address (the original testExploit fails with CreateCollision).
    function _newExploit() internal returns (Exploit) {
        return new Exploit{salt: bytes32(uint256(0xE6D))}();
    }

    /// The PoC's pre-work: the exploit contract stakes 100 USDT, then time moves 54 s forward.
    function _stakeAndWarp() internal returns (Exploit exploit) {
        exploit = _newExploit();
        exploit.stake();
        vm.warp(ATTACK_TIME);
    }

    /// Settled-reserve price of EGD in USDT (1e18 = 1 USDT), the way the patched getEGDPrice computes it.
    function _reservePrice() internal view returns (uint256) {
        (uint256 r0, uint256 r1,) = IPancakePair(address(EGD_USDT_LPPool)).getReserves();
        return egd < usdt ? r1 * 1e18 / r0 : r0 * 1e18 / r1;
    }

    /// Control: on the original code the same attack drains the reward bank.
    function test_vulnerable_flashLoanClaimDrainsRewardBank() public {
        Exploit exploit = _stakeAndWarp();
        uint256 bankBefore = IERC20(egd).balanceOf(EGD_Finance);
        exploit.harvest();
        uint256 profit = IERC20(usdt).balanceOf(address(this));
        uint256 bankLoss = bankBefore - IERC20(egd).balanceOf(EGD_Finance);
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: EGD paid out of EGD_Finance", bankLoss, 18);
        assertGt(profit, 36_000 ether, "attacker should net > 36,000 USDT");
        assertGt(bankLoss, 5_000_000 ether, "reward bank should lose > 5M EGD");
    }

    /// Same attack (stake, wait 54 s, flash-loan harvest) against the patched logic.
    /// The claim inside the flash swap is now priced from the pair's settled reserves, so the
    /// 54 s reward stays worth 0.000342 USDT; the attacker cannot pay back the flash loans.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Exploit exploit = _stakeAndWarp();
        uint256 bankBefore = IERC20(egd).balanceOf(EGD_Finance);
        uint256 pairUsdtBefore = IERC20(usdt).balanceOf(address(EGD_USDT_LPPool));

        vm.expectRevert("BEP20: transfer amount exceeds balance");
        exploit.harvest();

        emit log_named_decimal_uint("patched: EGD in EGD_Finance before", bankBefore, 18);
        emit log_named_decimal_uint("patched: EGD in EGD_Finance after", IERC20(egd).balanceOf(EGD_Finance), 18);
        assertEq(IERC20(egd).balanceOf(EGD_Finance), bankBefore, "reward bank keeps its EGD");
        assertEq(IERC20(usdt).balanceOf(address(EGD_USDT_LPPool)), pairUsdtBefore, "pair keeps its USDT");
        assertEq(IERC20(usdt).balanceOf(address(this)), 0, "attacker gains nothing");
    }

    /// The same claim inside the flash swap, with the reward quota the attack accrued,
    /// pays at the settled price: the payout does not change when the pair is drained.
    function test_patched_flashSwapDoesNotMovePrice() public {
        _applyPatch();
        _stakeAndWarp();
        uint256 fair = IEGD_Finance(EGD_Finance).getEGDPrice();
        assertEq(fair, _reservePrice(), "price = settled reserve ratio");

        // Drain 99.99999925% of the pair's USDT balance without settling (what the flash swap does).
        uint256 pairUsdt = IERC20(usdt).balanceOf(address(EGD_USDT_LPPool));
        vm.prank(address(EGD_USDT_LPPool));
        IERC20(usdt).transfer(address(0xdead), pairUsdt * 9_999_999_925 / 10_000_000_000);
        emit log_named_decimal_uint("patched: price with pair drained (unsettled)", IEGD_Finance(EGD_Finance).getEGDPrice(), 18);
        assertEq(IEGD_Finance(EGD_Finance).getEGDPrice(), fair, "unsettled balance change does not move the price");
    }

    /// A swap in the same block (here the stake's own USDT->EGD rebuy, as in the Playground
    /// replay, where setup and attack share one block) makes the claim refuse to pay.
    function test_patched_claimRefusesPriceSetThisBlock() public {
        _applyPatch();
        Exploit exploit = _newExploit();
        exploit.stake(); // rebuy swap writes the pair's reserves in this block
        uint256 bankBefore = IERC20(egd).balanceOf(EGD_Finance);
        vm.expectRevert("price moved this block");
        exploit.harvest();
        assertEq(IERC20(egd).balanceOf(EGD_Finance), bankBefore, "reward bank keeps its EGD");
    }

    /// Same-block manipulation with real swaps: sell EGD into the pair (its settled reserves move,
    /// the price drops), then claim. The claim reverts instead of paying at the dumped price.
    function test_patched_swapThenClaimReverts() public {
        _applyPatch();
        _stakeSelf();
        address[] memory buy = new address[](2);
        buy[0] = usdt;
        buy[1] = egd;
        address[] memory sell = new address[](2);
        sell[0] = egd;
        sell[1] = usdt;

        // Earlier block: get EGD to dump (EGD stores scaled balances, so deal() cannot mint it).
        deal(usdt, address(this), 50_000 ether);
        IERC20(usdt).approve(address(pancakeRouter), type(uint256).max);
        pancakeRouter.swapExactTokensForTokensSupportingFeeOnTransferTokens(
            50_000 ether, 0, buy, address(this), block.timestamp
        );
        vm.warp(block.timestamp + 1 days);
        vm.roll(block.number + 28_800);

        // Attack block: dump the EGD, then claim.
        uint256 priceBefore = IEGD_Finance(EGD_Finance).getEGDPrice();
        IERC20(egd).approve(address(pancakeRouter), type(uint256).max);
        pancakeRouter.swapExactTokensForTokensSupportingFeeOnTransferTokens(
            IERC20(egd).balanceOf(address(this)), 0, sell, address(this), block.timestamp
        );
        uint256 priceAfter = IEGD_Finance(EGD_Finance).getEGDPrice();
        emit log_named_decimal_uint("patched: settled price before dump", priceBefore, 18);
        emit log_named_decimal_uint("patched: settled price after dump", priceAfter, 18);
        assertLt(priceAfter, priceBefore, "dump lowered the settled price");

        uint256 bankBefore = IERC20(egd).balanceOf(EGD_Finance);
        vm.expectRevert("price moved this block");
        IEGD_Finance(EGD_Finance).claimAllReward();
        assertEq(IERC20(egd).balanceOf(EGD_Finance), bankBefore, "reward bank keeps its EGD");
    }

    /// Honest staker: stake, wait, claim in a later block. The payout is quota / settled price.
    function test_patched_honestClaimPaysAtSettledPrice() public {
        _applyPatch();
        _stakeSelf();
        uint256[] memory list = IEGDFinanceView(EGD_Finance).checkUserStakeList(address(this));
        (,,,, uint256 rates,) = IEGDFinanceView(EGD_Finance).userSlot(address(this), list[0]);

        vm.warp(block.timestamp + 1 days);
        vm.roll(block.number + 28_800);
        uint256 quota = 1 days * rates;
        uint256 expected = quota * 1e18 / _reservePrice();

        uint256 egdBefore = IERC20(egd).balanceOf(address(this));
        uint256 bankBefore = IERC20(egd).balanceOf(EGD_Finance);
        IEGD_Finance(EGD_Finance).claimAllReward();
        (, uint256 totalClaimed,,,,) = IEGDFinanceView(EGD_Finance).userInfo(address(this));
        (,,, uint256 claimTime,, uint256 claimedQuota) = IEGDFinanceView(EGD_Finance).userSlot(address(this), list[0]);

        emit log_named_decimal_uint("honest: 1-day quota (USDT)", quota, 18);
        emit log_named_decimal_uint("honest: settled price (USDT/EGD)", _reservePrice(), 18);
        emit log_named_decimal_uint("honest: EGD paid", totalClaimed, 18);
        assertEq(totalClaimed, expected, "payout = quota / settled price");
        // EGD stores balances divided by a scale factor, so a transfer drops the last few digits.
        assertApproxEqAbs(bankBefore - IERC20(egd).balanceOf(EGD_Finance), expected, 1e6, "bank pays that");
        assertGt(IERC20(egd).balanceOf(address(this)), egdBefore, "staker receives EGD");
        assertEq(claimedQuota, quota, "quota accounted");
        assertEq(claimTime, block.timestamp, "claim time advanced");
    }

    function _stakeSelf() internal {
        deal(usdt, address(this), 100 ether);
        IEGD_Finance(EGD_Finance).bond(INVITOR);
        IERC20(usdt).approve(EGD_Finance, 100 ether);
        IEGD_Finance(EGD_Finance).stake(100 ether);
    }
}
