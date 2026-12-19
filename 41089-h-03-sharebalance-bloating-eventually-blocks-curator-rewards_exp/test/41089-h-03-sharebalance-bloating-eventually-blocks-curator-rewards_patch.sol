// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: a full sell calls shareBalance.remove instead of set(sender, 0).
// The original test is the control; this file cannot import both copies.
import "../patch/src/test/41089-h-03-sharebalance-bloating-eventually-blocks-curator-rewards.sol";

contract Holder {
    Cred internal cred;

    constructor(Cred cred_) {
        cred = cred_;
    }

    function buy(uint256 credId_, uint256 amount_) external {
        cred.buyShareCred(credId_, amount_);
    }

    function sell(uint256 credId_, uint256 amount_) external {
        cred.sellShareCred(credId_, amount_);
    }
}

/// Patch verification for Phi H-03 (finding 41089): zero-balance curator entries
/// stay in the EnumerableMap and eventually make distribute() exceed the block
/// gas limit. The control is test_exploit in the original test file.
contract CredShareBalanceBloatPatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 n = e.SAMPLE_TRADERS();
        for (uint256 i = 0; i < n; i++) {
            e.seedTrader();
        }

        Cred cred = e.cred();
        uint256 credId = e.CRED_ID();
        assertEq(cred.shareBalanceLength(credId), 0, "full sells removed every entry");

        vm.expectRevert(bytes("orphaned entries missing (call seedTrader first)"));
        e.run();

        assertEq(cred.shareBalanceLength(credId), 0, "map still empty after the reverted attack");
        assertEq(e.extrapolatedGas(), 0, "the 4000-trader extrapolation never ran");

        Holder honest = new Holder(cred);
        honest.buy(credId, 4);
        assertEq(cred.shareBalanceLength(credId), 1, "only the current holder is tracked");
        (address key, uint256 bal) = cred.shareBalanceAt(credId, 0);
        assertEq(key, address(honest));
        assertEq(bal, 4);

        (uint256 touched, uint256 gasUsed) = e.distributor().distribute(credId);
        emit log_named_uint("distribute touched", touched);
        emit log_named_uint("distribute gas", gasUsed);
        assertEq(touched, 1, "distribute enumerates the live holder only");
        assertEq(e.distributor().pendingRewards(credId, address(honest)), 4, "live holder accrued 4");
        assertLt(gasUsed, 100_000, "one live holder is cheap to enumerate");
    }

    function test_patched_partialSellKeepsTheEntryAndFullSellRemovesIt() public {
        Cred cred = new Cred();
        CuratorRewardsDistributor distributor = new CuratorRewardsDistributor(cred);
        Holder a = new Holder(cred);
        Holder b = new Holder(cred);

        a.buy(1, 4);
        a.buy(1, 1);
        assertEq(cred.shareBalanceLength(1), 1, "a top-up does not add a second entry");
        _assertAt(cred, 0, address(a), 5);

        a.sell(1, 1);
        assertEq(cred.shareBalanceLength(1), 1, "partial sell keeps the entry");
        _assertAt(cred, 0, address(a), 4);

        b.buy(1, 7);
        assertEq(cred.shareBalanceLength(1), 2);
        _assertAt(cred, 1, address(b), 7);

        a.sell(1, 4);
        assertEq(cred.shareBalanceLength(1), 1, "full sell removed A");
        _assertAt(cred, 0, address(b), 7);

        (uint256 touched, uint256 gasUsed) = distributor.distribute(1);
        emit log_named_uint("honest distribute touched", touched);
        emit log_named_uint("honest distribute gas", gasUsed);
        assertEq(touched, 1);
        assertEq(distributor.pendingRewards(1, address(b)), 7, "B accrued its 7 shares");
        assertEq(distributor.pendingRewards(1, address(a)), 0, "a removed curator is not paid");
        assertLt(gasUsed, 100_000, "one live holder is cheap to enumerate");

        a.buy(1, 3);
        assertEq(cred.shareBalanceLength(1), 2, "re-buy after a full exit inserts a new entry");
        _assertAt(cred, 0, address(b), 7);
        _assertAt(cred, 1, address(a), 3);

        (touched,) = distributor.distribute(1);
        assertEq(touched, 2, "both current holders are enumerated");
        assertEq(distributor.pendingRewards(1, address(a)), 3);
        assertEq(distributor.pendingRewards(1, address(b)), 14, "B accrued another 7");
    }

    function _assertAt(Cred cred, uint256 index, address who, uint256 amount) internal view {
        (address key, uint256 bal) = cred.shareBalanceAt(1, index);
        assertEq(key, who);
        assertEq(bal, amount);
    }
}
