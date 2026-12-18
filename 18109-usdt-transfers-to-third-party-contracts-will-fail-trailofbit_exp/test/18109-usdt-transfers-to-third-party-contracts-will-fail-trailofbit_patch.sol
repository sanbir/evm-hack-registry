// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MesonRelease sets the allowance with
// the ERC-20 `approve` (the call Meson switched to in its "Fix TOB issue 11" commit) through a
// low-level call that accepts USDT's empty return data, and the model's third-party ContractWallet
// pulls with the same USDT-aware call. Everything else, including the Exploit and the run it
// performs, is byte-for-byte the vulnerable file.
import "../patch/src/test/18109-usdt-transfers-to-third-party-contracts-will-fail-trailofbit.sol";

/// A token whose approve reports failure by returning false.
contract FalseApproveToken {
    function approve(address, uint256) external pure returns (bool) {
        return false;
    }
}

// Patch verification for finding 18109 (USDT release to a third-party contract reverts).
// The control (the release reverts on the original code and the USDT stays in the pool) is the
// PoC's own test, test/18109-usdt-transfers-to-third-party-contracts-will-fail-trailofbit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18109PatchTest is Test {
    uint256 constant N = 1000e6;
    address constant BENEFICIARY = 0x2222222222222222222222222222222222222222;

    /// Same run, patched code: the USDT release no longer reverts, so the run's own check that
    /// the USDT release failed (`require(usdtReleased == false, ...)`) reverts. The same release,
    /// replayed step by step, pays the beneficiary and leaves nothing in the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("usdt release returned"));
        e.run();

        // The same steps as run(), against the patched contracts.
        UsdtLike usdt = new UsdtLike();
        ContractWallet wallet = new ContractWallet();
        MesonRelease pool = new MesonRelease();
        usdt.mint(address(pool), N);
        assertEq(usdt.balanceOf(address(pool)), N, "parked");

        pool.releaseToContract(address(usdt), address(wallet), BENEFICIARY, N);

        assertEq(usdt.balanceOf(address(pool)), 0, "nothing stuck in the pool");
        assertEq(usdt.balanceOf(BENEFICIARY), N, "beneficiary paid in USDT");
        assertEq(usdt.allowance(address(pool), address(wallet)), 0, "allowance fully used");

        console2.log("USDT left in pool");
        console2.log(usdt.balanceOf(address(pool)));
        console2.log("USDT paid to beneficiary");
        console2.log(usdt.balanceOf(BENEFICIARY));
    }

    /// Tokens that return true still work: the ReturningToken release from the PoC's control pays
    /// the beneficiary exactly as before.
    function test_patched_returningTokenReleaseStillWorks() public {
        ReturningToken standard = new ReturningToken();
        ContractWallet wallet = new ContractWallet();
        MesonRelease pool = new MesonRelease();
        standard.mint(address(pool), N);

        pool.releaseToContract(address(standard), address(wallet), BENEFICIARY, N);

        assertEq(standard.balanceOf(BENEFICIARY), N, "beneficiary paid");
        assertEq(standard.balanceOf(address(pool)), 0, "pool emptied");
        assertEq(standard.allowance(address(pool), address(wallet)), 0, "allowance fully used");
    }

    /// The return-value check still means something: a token whose approve returns false makes
    /// the release revert instead of calling the contract.
    function test_patched_falseApproveReverts() public {
        FalseApproveToken bad = new FalseApproveToken();
        ContractWallet wallet = new ContractWallet();
        MesonRelease pool = new MesonRelease();

        vm.expectRevert(bytes("approve failed"));
        pool.releaseToContract(address(bad), address(wallet), BENEFICIARY, N);
    }
}
