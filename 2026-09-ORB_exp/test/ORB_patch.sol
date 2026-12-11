// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {ORBExploit, IERC20, IPair, IWBNB} from "./ORB_exp.sol";

// Patch verification for the ORB (Sep 2026) refund-before-burnLP reentrancy.
//
// The fix (patch/fix.diff): ORBCore._sellToken() calls burnLP() BEFORE it sends the
// seller's BNB (userBNB) back, instead of after. Swap and burn of one sell are then
// adjacent, with no call to the seller in between. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/ORBCore.sol) compiled
// with the on-chain contract's exact compiler settings, immutables carried over; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline (the 70-deep re-entry needs more than the fork's 70M block gas limit per
// call, as in the Playground, which runs the attack with a 900M gas limit):
//   _shared/run_poc.sh 2026-09-ORB_exp --disable-block-gas-limit -vv

/// An ORB holder that sells through the token's receive() and records the pair's ORB
/// reserve at the moment Core refunds it (the userBNB refund is the last ETH it gets).
contract RefundObserver {
    IERC20 internal constant ORB = IERC20(0xC4D27261C06407053Cad16Cb825ecc0eEE7ee7d7);
    IPair internal constant PAIR = IPair(0x64fad72e5dde70B2960497744B348FD64Cb4788c);
    uint256 public orbReserveAtLastRefund;
    uint256 public refunds;

    function sell(uint256 trigger) external payable {
        (bool ok,) = address(ORB).call{value: trigger}("");
        require(ok, "sell failed");
    }

    receive() external payable {
        (, uint112 r1,) = PAIR.getReserves(); // token1 = ORB
        orbReserveAtLastRefund = r1;
        refunds++;
    }
}

contract ORBPatchTest is Test {
    IERC20 internal constant ORB = IERC20(0xC4D27261C06407053Cad16Cb825ecc0eEE7ee7d7);
    address internal constant CORE = 0x24B6308AB84B182d0598b73d21a42f4C2bb33C18;
    IPair internal constant PAIR = IPair(0x64fad72e5dde70B2960497744B348FD64Cb4788c);
    IWBNB internal constant WBNB = IWBNB(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    address internal constant ATTACKER = 0xd8B49172B1A33e77C2619a78e08471FaCFf5dAd3;
    address internal constant MOOLAH = 0x8F73b65B4caAf64FBA2aF91cC5D4a2A1318E5D8C;

    string constant PATCHED_RUNTIME = "patch/runtime/0x24b6308ab84b182d0598b73d21a42f4c2bb33c18.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 121_296_109); // same fork block as ORB_exp.sol
        vm.label(CORE, "ORBCore");
        vm.label(address(ORB), "ORBToken");
        vm.label(address(PAIR), "ORB/WBNB pair");
    }

    function _applyPatch() internal {
        vm.etch(CORE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _reserves() internal view returns (uint256 wbnb, uint256 orb) {
        (uint112 r0, uint112 r1,) = PAIR.getReserves(); // token0 = WBNB
        return (r0, r1);
    }

    function _deployExploit() internal returns (ORBExploit exploit) {
        vm.startPrank(ATTACKER, ATTACKER);
        exploit = new ORBExploit();
        ORB.approve(address(exploit), type(uint256).max);
        vm.stopPrank();
    }

    /// Control: on the original ORBCore the same attack drains the pair's WBNB.
    function test_vulnerable_pairDrained() public {
        (uint256 wbnbBefore,) = _reserves();
        uint256 balBefore = ATTACKER.balance;
        ORBExploit exploit = _deployExploit();
        vm.prank(ATTACKER, ATTACKER);
        exploit.attack();
        uint256 profit = ATTACKER.balance - balBefore;
        (uint256 wbnbAfter, uint256 orbAfter) = _reserves();
        emit log_named_decimal_uint("vulnerable: attacker BNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB before", wbnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB after", wbnbAfter, 18);
        emit log_named_decimal_uint("vulnerable: pair ORB after", orbAfter, 18);
        assertGt(profit, 45 ether, "vulnerable Core: attacker nets > 45 BNB");
        assertLt(wbnbAfter, 0.1 ether, "vulnerable Core: pair WBNB drained");
    }

    /// The same attack against the patched ORBCore: the re-entry still nests 70 deep, but
    /// every burnLP now runs before the big buy, against the full pool. After the buy no
    /// burn is left, the final sell returns far less WBNB than the buy cost, and the
    /// attacker cannot repay Moolah's WBNB flash loan.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 wbnbBefore, uint256 orbBefore) = _reserves();
        uint256 attackerBnb = ATTACKER.balance;
        uint256 attackerOrb = ORB.balanceOf(ATTACKER);
        uint256 moolahWbnb = WBNB.balanceOf(MOOLAH);

        ORBExploit exploit = _deployExploit();
        vm.expectRevert(bytes("transferFrom reverted"));
        vm.prank(ATTACKER, ATTACKER);
        exploit.attack();

        (uint256 wbnbAfter, uint256 orbAfter) = _reserves();
        emit log_named_decimal_uint("patched: pair WBNB after", wbnbAfter, 18);
        emit log_named_decimal_uint("patched: pair ORB after", orbAfter, 18);
        assertEq(wbnbAfter, wbnbBefore, "pair keeps its WBNB");
        assertEq(orbAfter, orbBefore, "pair keeps its ORB");
        assertEq(ATTACKER.balance, attackerBnb, "attacker gains no BNB");
        assertEq(ORB.balanceOf(ATTACKER), attackerOrb, "attacker keeps its ORB");
        assertEq(WBNB.balanceOf(MOOLAH), moolahWbnb, "lender keeps its WBNB");
    }

    /// Why it reverts: give the exploit the WBNB it is short so the flash loan can be
    /// repaid. The attack then completes, and the attacker ends up far below that gift:
    /// the drain is a loss once burnLP can no longer run after the buy.
    function test_patched_attackLosesMoneyWhenFunded() public {
        _applyPatch();
        uint256 gift = 200_000 ether;
        ORBExploit exploit = _deployExploit();
        vm.deal(address(this), gift);
        WBNB.deposit{value: gift}();
        WBNB.transfer(address(exploit), gift);

        uint256 balBefore = ATTACKER.balance;
        vm.prank(ATTACKER, ATTACKER);
        exploit.attack();
        uint256 got = ATTACKER.balance - balBefore;
        emit log_named_decimal_uint("patched: WBNB gifted to the exploit", gift, 18);
        emit log_named_decimal_uint("patched: BNB the attacker ends with", got, 18);
        emit log_named_decimal_uint("patched: attack loss (gift - result)", gift - got, 18);
        assertLt(got, gift - 50_000 ether, "the attack loses more than 50,000 BNB");
    }

    /// Selling still works: an ORB holder sends 0.0005 BNB to the token, Core sells half of
    /// its ORB, refunds the trigger and pays out the BNB proceeds, and burnLP has already
    /// shrunk the pair's ORB reserve by 60% of the sold amount when the payout arrives.
    function test_patched_sellStillWorksAndBurnsFirst() public {
        _applyPatch();
        RefundObserver seller = new RefundObserver();
        uint256 orbIn = 1_000 ether;
        vm.prank(ATTACKER);
        ORB.transfer(address(seller), orbIn); // plain wallet-to-contract transfer, no tax
        uint256 held = ORB.balanceOf(address(seller));
        vm.deal(address(seller), 0);

        (uint256 wbnbBefore, uint256 orbBefore) = _reserves();
        uint256 trigger = 5 * 1e14; // 0.0005 BNB -> mulNumber 5 -> sell 50%
        vm.deal(address(this), trigger);
        seller.sell{value: trigger}(trigger);

        uint256 sold = held * 5 / 10;
        uint256 burned = sold * 6000 / 10000;
        (uint256 wbnbAfter, uint256 orbAfter) = _reserves();
        emit log_named_decimal_uint("patched: ORB sold", sold, 18);
        emit log_named_decimal_uint("patched: BNB received (trigger refund + proceeds)", address(seller).balance, 18);
        emit log_named_decimal_uint("patched: pair ORB reserve at the payout", seller.orbReserveAtLastRefund(), 18);

        assertEq(ORB.balanceOf(address(seller)), held - sold, "half of the ORB was sold");
        assertGt(address(seller).balance, trigger, "seller got the trigger back plus BNB proceeds");
        assertLt(wbnbAfter, wbnbBefore, "proceeds came out of the pair");
        assertEq(orbAfter, orbBefore + sold - burned, "pair ORB = before + sold - burnLP");
        assertEq(seller.refunds(), 2, "trigger refund + userBNB payout");
        assertEq(seller.orbReserveAtLastRefund(), orbAfter, "burnLP + sync ran before the payout");
    }
}
