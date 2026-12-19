// SPDX-License-Identifier: MIT
pragma solidity 0.8.13;

import "forge-std/Test.sol";

// Patched Syndicate: unstake() re-snapshots sETHUserClaimForKnot against the
// remaining balance, the fix Stakehouse shipped after C4 H-04.
import {Syndicate} from "../patch/src/src/syndicate/Syndicate.sol";
import {MockERC20} from "../src/testing/MockERC20.sol";
import {MockStakeHouseUniverse} from "../src/testing/MockStakeHouseUniverse.sol";
import {MockSlotRegistry} from "../src/testing/MockSlotRegistry.sol";
import {IStakeHouseUniverse} from "@blockswaplab/stakehouse-contract-interfaces/contracts/interfaces/IStakeHouseUniverse.sol";
import {ISlotSettlementRegistry} from "@blockswaplab/stakehouse-contract-interfaces/contracts/interfaces/ISlotSettlementRegistry.sol";

/// @dev Same getter-override harness as the PoC; reward/unstake paths come from
/// the patched Syndicate.
contract SyndicateHarness is Syndicate {
    address public uni;
    address public slotReg;

    constructor(address _uni, address _slotReg, address _owner, bytes[] memory _keys) {
        uni = _uni;
        slotReg = _slotReg;
        _initialize(_owner, 0, new address[](0), _keys);
    }

    function getStakeHouseUniverse() internal view override returns (IStakeHouseUniverse) {
        return IStakeHouseUniverse(uni);
    }

    function getSlotRegistry() internal view override returns (ISlotSettlementRegistry) {
        return ISlotSettlementRegistry(slotReg);
    }
}

// Patch verification for finding 43027 (H-04: unstake leaves sETHUserClaimForKnot
// snapshotted at the pre-unstake balance). The control (the unstaker is shorted
// 2.4 ETH on the original code) is the PoC's own tests in
// test/43027-h-04-unstaking-does-not-update-the-mapping-sethuserclaimfork_exp.sol.
//
// Run offline: forge test --offline -vv
contract PoC_43027_PatchTest is Test {
    bytes internal constant KNOT = hex"0102030405";
    address internal constant HOUSE = address(0xBEEF);

    address internal constant ALICE = address(0xA11CE);
    address internal constant CAROL = address(0xCA201);

    MockERC20 internal sETH;
    MockStakeHouseUniverse internal uni;
    MockSlotRegistry internal slot;
    SyndicateHarness internal syndicate;

    function _keys() internal pure returns (bytes[] memory k) {
        k = new bytes[](1);
        k[0] = KNOT;
    }

    function _amt(uint256 a) internal pure returns (uint256[] memory arr) {
        arr = new uint256[](1);
        arr[0] = a;
    }

    function setUp() public {
        uni = new MockStakeHouseUniverse();
        slot = new MockSlotRegistry();
        sETH = new MockERC20("sETH", "sETH", address(this));

        uni.setAssociatedHouseForKnot(KNOT, HOUSE);
        slot.setShareTokenForHouse(HOUSE, address(sETH));

        syndicate = new SyndicateHarness(address(uni), address(slot), address(this), _keys());

        sETH.transfer(ALICE, 10 ether);
        sETH.transfer(CAROL, 10 ether);
    }

    function _accrue(uint256 balanceTarget) internal {
        vm.deal(address(syndicate), balanceTarget);
    }

    function _stake(address who, uint256 amount) internal {
        vm.startPrank(who);
        sETH.approve(address(syndicate), amount);
        syndicate.stake(_keys(), _amt(amount), who);
        vm.stopPrank();
    }

    /// Same Alice/Carol window as the PoC: after a partial unstake the remaining
    /// 2 sETH is paid the same 5.0 ETH as a fresh 2 sETH stake, and the claim
    /// debt is snapshotted at accPerShare * 2 rather than left at accPerShare * 5.
    function test_patched_exploitBlocked() public {
        _stake(ALICE, 5 ether);
        _accrue(8 ether);

        uint256 aliceEthAfterP1;
        {
            uint256 before = ALICE.balance;
            vm.prank(ALICE);
            syndicate.unstake(ALICE, ALICE, _keys(), _amt(3 ether));
            aliceEthAfterP1 = ALICE.balance - before;
        }
        assertEq(aliceEthAfterP1, 4 ether, "phase-1 claim on 5 shares");
        assertEq(syndicate.sETHStakedBalanceForKnot(KNOT, ALICE), 2 ether, "alice now holds 2 sETH");
        assertEq(syndicate.sETHUserClaimForKnot(KNOT, ALICE), 1.6 ether, "debt snapshotted at remaining 2 shares");

        _stake(CAROL, 2 ether);
        assertEq(syndicate.sETHStakedBalanceForKnot(KNOT, CAROL), 2 ether);
        assertEq(syndicate.sETHUserClaimForKnot(KNOT, CAROL), 1.6 ether, "honest claim-debt for 2 shares");
        assertEq(
            syndicate.sETHStakedBalanceForKnot(KNOT, ALICE),
            syndicate.sETHStakedBalanceForKnot(KNOT, CAROL),
            "identical remaining stake"
        );

        _accrue(24 ether);

        uint256 aliceClaim;
        {
            uint256 before = ALICE.balance;
            vm.prank(ALICE);
            syndicate.claimAsStaker(ALICE, _keys());
            aliceClaim = ALICE.balance - before;
        }

        uint256 carolClaim;
        {
            uint256 before = CAROL.balance;
            vm.prank(CAROL);
            syndicate.claimAsStaker(CAROL, _keys());
            carolClaim = CAROL.balance - before;
        }

        assertEq(aliceClaim, 5.0 ether, "unstaker paid the fair 2-share window");
        assertEq(carolClaim, 5.0 ether, "honest staker fair pay");
        assertEq(aliceClaim, carolClaim, "identical positions earn the same");
        assertEq(carolClaim - aliceClaim, 0, "no shortfall");
    }

    /// Honest partial unstake still works: remaining stake can be valued, claimed,
    /// and fully withdrawn.
    function test_patched_remainingStakeStillClaimsAndUnstakes() public {
        _stake(ALICE, 5 ether);
        _accrue(8 ether);

        vm.prank(ALICE);
        syndicate.unstake(ALICE, ALICE, _keys(), _amt(3 ether));

        uint256 unclaimed = syndicate.calculateUnclaimedFreeFloatingETHShare(KNOT, ALICE);
        assertEq(unclaimed, 0, "remaining 2 shares start even after the snapshot");

        // Same second window as the PoC: a fresh 2 sETH joins, then more rewards.
        _stake(CAROL, 2 ether);
        _accrue(24 ether);
        syndicate.updateAccruedETHPerShares();
        unclaimed = syndicate.calculateUnclaimedFreeFloatingETHShare(KNOT, ALICE);
        assertEq(unclaimed, 5.0 ether, "remaining 2 shares earn the next window");

        uint256 beforeClaim = ALICE.balance;
        vm.prank(ALICE);
        syndicate.claimAsStaker(ALICE, _keys());
        assertEq(ALICE.balance - beforeClaim, 5.0 ether, "claim pays the remaining stake");

        uint256 sEthBefore = sETH.balanceOf(ALICE);
        vm.prank(ALICE);
        syndicate.unstake(ALICE, ALICE, _keys(), _amt(2 ether));
        assertEq(sETH.balanceOf(ALICE) - sEthBefore, 2 ether, "remaining sETH returned");
        assertEq(syndicate.sETHStakedBalanceForKnot(KNOT, ALICE), 0, "position closed");
        assertEq(syndicate.sETHUserClaimForKnot(KNOT, ALICE), 0, "debt cleared with the last shares");
    }

    receive() external payable {}
}
