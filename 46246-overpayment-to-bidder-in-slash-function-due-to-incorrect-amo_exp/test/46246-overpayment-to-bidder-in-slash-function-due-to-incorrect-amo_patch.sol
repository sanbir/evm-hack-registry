// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ProviderRegistry.slash pays the
// bidder `residualAmt` (the decayed amount it debits from the provider) instead of the full
// `amt`, the change Primev shipped in mev-commit commit 81cfa8a. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo.sol";

// Patch verification for finding 46246 (Primev ProviderRegistry.slash overpays the bidder).
// The control (the overpayment happens on the original code) is the PoC's own test,
// test/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo_exp.sol.
//
// Run offline: forge test --offline -vv
contract PrimevSlashPatchTest is Test {
    /// Same run, patched registry: the bidder is paid the 0.5 ETH residual, so the exploit's
    /// check that it received the full 1 ETH fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ProviderRegistry reg = e.registry();
        Provider provider = e.provider();
        Bidder bidder = e.bidder();
        vm.deal(address(e), 3 ether);

        vm.expectRevert(bytes("bidder should get full amt (bug)"));
        e.run();

        // Rolled back: no overpayment reached the bidder, nothing left the Exploit.
        assertEq(address(bidder).balance, 0, "bidder not overpaid");
        assertEq(address(reg).balance, 0, "registry untouched");
        assertEq(reg.getProviderStake(address(provider)), 0, "no stake booked");
        assertEq(address(e).balance, 3 ether, "exploit keeps its ETH");

        // The same slash on the patched registry (stake 2 ETH, slash 1 ETH at 50%):
        // the bidder gets exactly what the provider is debited for.
        reg.setPreconfManager(address(this));
        vm.deal(address(provider), 2 ether);
        vm.prank(address(provider));
        reg.registerAndStake{value: 2 ether}();
        uint256 residualPercent = 50 * reg.PRECISION();
        reg.slash(1 ether, address(provider), payable(address(bidder)), residualPercent);

        assertEq(address(bidder).balance, 0.5 ether, "bidder gets the 0.5 ETH residual");
        assertEq(reg.getProviderStake(address(provider)), 1.475 ether, "provider debited 0.5 + 0.025 fee");
        assertEq(address(reg).balance, 1.5 ether, "registry keeps the stake plus the fee");
        assertGe(address(reg).balance, reg.getProviderStake(address(provider)), "registry stays solvent");
        console2.log("patched: bidder received (wei)", address(bidder).balance);
        console2.log("patched: registry balance (wei)", address(reg).balance);
        console2.log("patched: provider stake (wei)", reg.getProviderStake(address(provider)));
    }

    /// Slashing still works: with no decay the bidder gets the whole amount, with decay the
    /// residual; other providers' stakes stay fully backed by the registry's ETH.
    function test_patched_slashPaysResidualAndKeepsOtherStakesBacked() public {
        ProviderRegistry reg = new ProviderRegistry();
        reg.setPreconfManager(address(this));
        Provider p1 = new Provider();
        Provider p2 = new Provider();
        Bidder b1 = new Bidder();
        Bidder b2 = new Bidder();
        p1.stake{value: 2 ether}(reg);
        p2.stake{value: 3 ether}(reg);

        // 100% residual (no decay): the full slash amount goes to the bidder.
        reg.slash(1 ether, address(p1), payable(address(b1)), reg.ONE_HUNDRED_PERCENT());
        assertEq(address(b1).balance, 1 ether, "no decay: full amt");
        assertEq(reg.getProviderStake(address(p1)), 0.95 ether, "p1 debited 1 + 0.05 fee");

        // 0.5 ETH at 30% residual: the bidder gets 0.15 ETH, the provider is debited 0.15 + 5% fee.
        reg.slash(0.5 ether, address(p1), payable(address(b2)), 30 * reg.PRECISION());
        assertEq(address(b2).balance, 0.15 ether, "decayed: residual only");
        assertEq(reg.getProviderStake(address(p1)), 0.7925 ether, "p1 debited 0.15 + 0.0075 fee");

        // Every remaining stake is still covered by the registry's ETH.
        uint256 staked = reg.getProviderStake(address(p1)) + reg.getProviderStake(address(p2));
        assertEq(address(reg).balance, 5 ether - 1.15 ether, "registry paid out exactly 1.15 ETH");
        assertGe(address(reg).balance, staked, "stakes fully backed");
        assertEq(reg.getProviderStake(address(p2)), 3 ether, "p2 untouched");
    }
}
