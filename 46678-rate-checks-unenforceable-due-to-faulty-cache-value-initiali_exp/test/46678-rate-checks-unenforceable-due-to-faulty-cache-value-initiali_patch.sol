// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultOrderbook.allocateOrder()
// no longer seeds tokenToRate with the requested rates, the fix Royco shipped in commit
// 2129be28. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali.sol";

// Patch verification for finding 46678 (Royco VaultOrderbook rate cache seeded with the
// requested rate). The control (the attack succeeds on the original code) is the PoC's own
// test, test/46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali_exp.sol.
//
// Run offline: cd 46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali_exp && forge test --offline -vv
contract Finding46678PatchTest is Test {
    uint256 constant REQUESTED_RATE = 100 ether;
    uint256 constant DEPOSIT = 1000 ether;
    bytes32 constant CAMPAIGN = keccak256("real");

    function _order(Exploit e) internal view returns (VaultOrderbook.Order memory order, bytes32[] memory campaigns) {
        address[] memory tokens = new address[](1);
        tokens[0] = address(e.realReward());
        uint256[] memory rates = new uint256[](1);
        rates[0] = REQUESTED_RATE;
        order = VaultOrderbook.Order({
            ap: address(e.lp()),
            targetVault: address(e.vault()),
            tokensRequested: tokens,
            tokenRatesRequested: rates
        });
        campaigns = new bytes32[](1);
        campaigns[0] = CAMPAIGN;
    }

    /// Funds the LP with 1,000 BASE, approves the book and sets the vault's preview rate.
    function _fundLp(Exploit e, uint256 vaultRate) internal {
        e.vault().setCampaign(CAMPAIGN, vaultRate);
        e.base().mint(address(e.lp()), DEPOSIT);
        e.lp().approveToken(e.base(), address(e.book()), DEPOSIT);
    }

    /// Same attack, patched book: the rate check now sees only the vault's rate (0) and
    /// reverts, so the LP's 1,000 BASE is not taken.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token base = e.base();
        VaultOrderbook book = e.book();

        // 1) The PoC's own run() reverts on the patched book.
        vm.expectRevert(VaultOrderbook.OrderConditionsNotMet.selector);
        e.run();
        assertEq(base.balanceOf(address(this)), 0, "allocator got no BASE");
        assertEq(e.profit(), 0, "no profit recorded");
        assertEq(book.taken(), 0, "order not filled");

        // 2) The same calls step by step, so the LP's funded state survives the revert.
        _fundLp(e, 0);
        (VaultOrderbook.Order memory order, bytes32[] memory campaigns) = _order(e);
        vm.expectRevert(VaultOrderbook.OrderConditionsNotMet.selector);
        book.allocateOrder(order, campaigns, DEPOSIT);

        assertEq(base.balanceOf(address(e.lp())), DEPOSIT, "LP keeps its 1,000 BASE");
        assertEq(base.balanceOf(address(this)), 0, "allocator took nothing");
        assertEq(book.taken(), 0, "order not filled");
        assertEq(book.tokenToRate(address(e.realReward())), 0, "cache left clean");
        emit log_named_decimal_uint("patched: LP BASE after the attack", base.balanceOf(address(e.lp())), 18);
    }

    /// The book still fills honest orders: when the vault's rate after the deposit meets
    /// the requested rate, the order is filled and the cache is cleared for the next one.
    function test_patched_orderFilledWhenVaultMeetsRequestedRate() public {
        Exploit e = new Exploit();
        Token base = e.base();
        VaultOrderbook book = e.book();
        _fundLp(e, REQUESTED_RATE);
        (VaultOrderbook.Order memory order, bytes32[] memory campaigns) = _order(e);

        book.allocateOrder(order, campaigns, DEPOSIT);

        assertEq(base.balanceOf(address(this)), DEPOSIT, "deposit allocated");
        assertEq(base.balanceOf(address(e.lp())), 0, "LP funds moved");
        assertEq(book.taken(), DEPOSIT, "order filled");
        assertEq(book.tokenToRate(address(e.realReward())), 0, "cache cleared after the check");
    }

    /// The check is now real: a vault rate one wei below the request reverts, a rate above
    /// it fills.
    function test_patched_rateCheckBoundary() public {
        Exploit e = new Exploit();
        VaultOrderbook book = e.book();
        _fundLp(e, REQUESTED_RATE - 1);
        (VaultOrderbook.Order memory order, bytes32[] memory campaigns) = _order(e);

        vm.expectRevert(VaultOrderbook.OrderConditionsNotMet.selector);
        book.allocateOrder(order, campaigns, DEPOSIT);
        assertEq(e.base().balanceOf(address(e.lp())), DEPOSIT, "LP keeps its BASE below the rate");

        e.vault().setCampaign(CAMPAIGN, REQUESTED_RATE + 1);
        book.allocateOrder(order, campaigns, DEPOSIT);
        assertEq(book.taken(), DEPOSIT, "filled above the rate");
    }
}
