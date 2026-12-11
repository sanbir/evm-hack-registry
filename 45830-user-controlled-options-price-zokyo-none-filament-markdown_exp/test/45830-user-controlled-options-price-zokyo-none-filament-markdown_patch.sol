// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FlashDuels.joinDuel always
// enforces a 1 USDC floor on the caller-supplied option price (MIN_OPTION_PRICE), the
// minimum cap Zokyo recommended. Everything else is the vulnerable file, including the
// Exploit and the attack it runs.
import {Exploit, Usdc, Wallet, FlashDuels, OptionToken} from
    "../patch/src/test/45830-user-controlled-options-price-zokyo-none-filament-markdown.sol";

// Patch verification for finding 45830 (user-controlled option price in joinDuel).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45830-user-controlled-options-price-zokyo-none-filament-markdown_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45830PatchTest is Test {
    /// Same attack, patched FlashDuels: the 1 wei price is below the floor, so the
    /// attacker's join reverts and the whole run (honest join included) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usdc usdc = e.usdc();
        FlashDuels duels = e.duels();
        assertEq(duels.minOptionPrice(), 0, "setup: deployer floor disabled, as in the PoC");

        vm.expectRevert(bytes("min price"));
        e.run();

        // No option tokens minted, no USDC moved: both wallets keep their stake.
        assertEq(duels.optionToken().totalSupply(), 0, "no option tokens minted");
        assertEq(usdc.balanceOf(address(e.attacker())), 1_000_000, "attacker keeps 1 USDC, gains nothing");
        assertEq(usdc.balanceOf(address(e.honest())), 1_000_000_000, "honest keeps 1,000 USDC");
        assertEq(usdc.balanceOf(address(duels)), 0, "duel holds no USDC");
        emit log_named_uint("attacker USDC after blocked run", usdc.balanceOf(address(e.attacker())));
        emit log_named_uint("honest USDC after blocked run", usdc.balanceOf(address(e.honest())));
    }

    /// Any price below 1 USDC is rejected, not only 1 wei.
    function test_patched_priceJustBelowFloorReverts() public {
        (Usdc usdc, FlashDuels duels, Wallet w) = _duelWithWallet(0, 1_000_000);
        vm.expectRevert(bytes("min price"));
        w.join(duels, 999_999, 1_000_000);
        assertEq(usdc.balanceOf(address(duels)), 0, "nothing deposited");
    }

    /// Honest flow still works: two joiners at the 1 USDC floor price get option tokens
    /// in proportion to their wagers and settlement pays them back pro rata.
    function test_patched_joinAndSettleProRata() public {
        Usdc usdc = new Usdc();
        FlashDuels duels = new FlashDuels(usdc, 0);
        Wallet big = new Wallet();
        Wallet small = new Wallet();
        usdc.mint(address(big), 1_000_000_000);
        usdc.mint(address(small), 1_000_000);
        big.approve(usdc, address(duels), 1_000_000_000);
        small.approve(usdc, address(duels), 1_000_000);

        big.join(duels, 1_000_000, 1_000_000_000);
        // The cheapest price allowed: the small joiner still gets only 1e18 tokens per USDC.
        small.join(duels, 1_000_000, 1_000_000);
        OptionToken opt = duels.optionToken();
        assertEq(opt.balanceOf(address(big)), 1_000 ether, "1,000 USDC mints 1,000e18");
        assertEq(opt.balanceOf(address(small)), 1 ether, "1 USDC mints 1e18");
        assertEq(duels.totalWager(), 1_001_000_000, "wager recorded");

        address[] memory winners = new address[](2);
        winners[0] = address(big);
        winners[1] = address(small);
        duels.settle(winners);
        assertEq(usdc.balanceOf(address(big)), 999_999_999, "1,000 USDC joiner paid back (1 unit rounding)");
        assertEq(usdc.balanceOf(address(small)), 999_999, "1 USDC joiner paid back (1 unit rounding)");
        emit log_named_uint("1,000 USDC joiner payout", usdc.balanceOf(address(big)));
        emit log_named_uint("1 USDC joiner payout", usdc.balanceOf(address(small)));
    }

    /// The deployer's minOptionPrice still works on top of the floor.
    function test_patched_deployerMinRaisesFloor() public {
        (Usdc usdc, FlashDuels duels, Wallet w) = _duelWithWallet(2_000_000, 4_000_000);
        vm.expectRevert(bytes("min price"));
        w.join(duels, 1_000_000, 4_000_000);
        w.join(duels, 2_000_000, 4_000_000);
        assertEq(duels.optionToken().balanceOf(address(w)), 2 ether, "4 USDC at 2 USDC mints 2e18");
        assertEq(usdc.balanceOf(address(duels)), 4_000_000, "wager deposited");
    }

    function _duelWithWallet(uint256 minPrice, uint256 funds)
        internal
        returns (Usdc usdc, FlashDuels duels, Wallet w)
    {
        usdc = new Usdc();
        duels = new FlashDuels(usdc, minPrice);
        w = new Wallet();
        usdc.mint(address(w), funds);
        w.approve(usdc, address(duels), funds);
    }
}
