// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultRewarder keeps the part of
// `tokensClaimed * PRECISION` that the per-share division drops in a new `remainder` (appended
// after the last state variable) and adds it to the next claim. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/35119-h-6-loss-of-rewards-due-to-continuous-griefing-attacks-on-l2.sol";

// Patch verification for finding 35119 (L2 reward drips round the per-share index to zero).
// The control (the grief succeeds on the original code) is the PoC's own test,
// test/35119-h-6-loss-of-rewards-due-to-continuous-griefing-attacks-on-l2_exp.sol.
//
// Run offline: cd 35119-h-6-loss-of-rewards-due-to-continuous-griefing-attacks-on-l2_exp && forge test --offline -vv
contract Finding35119PatchTest is Test {
    address internal constant USER = 0x2222222222222222222222222222222222222222;
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    /// Same Exploit, patched vault. run() ends with the PoC's own `require(userGot == 0, "user")`;
    /// with the remainder carried the shareholder is paid, so that check reverts and the run is
    /// rolled back. The same 100 drips are then replayed on the exploit's own vault without the
    /// asserting wrapper: the shareholder receives all 9900 and nothing is stranded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        RewardSource source = e.source();
        VaultRewarder vault = e.vault();

        vm.expectRevert(bytes("user"));
        e.run();

        // The revert rolled everything back.
        assertEq(token.balanceOf(address(vault)), 0, "vault untouched");
        assertEq(vault.accumulated(), 0, "index untouched");

        // The grief's exact steps: fund 9900, deposit 100 shares, 100 permissionless claims of 99.
        token.mint(address(source), e.N());
        vault.deposit(USER, 100);
        for (uint256 i = 0; i < e.ROUNDS(); i++) {
            vault.claimRewardTokens();
        }
        assertEq(vault.accumulated(), 99, "index reaches 99");
        assertEq(vault.remainder(), 0, "no remainder left");

        uint256 got = vault.claim(USER);
        assertEq(got, 9900, "shareholder paid all 9900");
        assertEq(token.balanceOf(USER), 9900, "shareholder balance");
        assertEq(token.balanceOf(address(vault)), 0, "nothing stranded in the vault");

        console2.log("patched: shareholder got", got);
        console2.log("patched: vault left", token.balanceOf(address(vault)));
    }

    /// Honest flow with two shareholders. A large claim credits the index exactly as before;
    /// drips below one index unit are carried, not lost; every claimed token is paid out pro rata.
    function test_patched_rewardsSplitAcrossShareholders() public {
        RewardToken token = new RewardToken();
        RewardSource bigSource = new RewardSource(token, 10_000);
        VaultRewarder vault = new VaultRewarder(token, bigSource);
        vault.deposit(ALICE, 60);
        vault.deposit(BOB, 40);

        // One claim of 10000 over 100 shares: index +100, exactly as the original code would do.
        token.mint(address(bigSource), 10_000);
        vault.claimRewardTokens();
        assertEq(vault.accumulated(), 100, "large claim credited as before");
        assertEq(vault.remainder(), 0, "no remainder on an exact claim");
        assertEq(vault.claim(ALICE), 6000, "alice 60%");
        assertEq(vault.claim(BOB), 4000, "bob 40%");
        assertEq(token.balanceOf(address(vault)), 0, "first round paid out");

        // Sub-unit drips: 50 claims of 3 (150 total) over 100 shares. Each claim alone rounds to 0.
        RewardToken token2 = new RewardToken();
        RewardSource dripSource = new RewardSource(token2, 3);
        VaultRewarder vault2 = new VaultRewarder(token2, dripSource);
        vault2.deposit(ALICE, 60);
        vault2.deposit(BOB, 40);
        token2.mint(address(dripSource), 300);
        for (uint256 i = 0; i < 50; i++) {
            vault2.claimRewardTokens();
        }
        assertEq(vault2.accumulated(), 1, "150 units over 100 shares: index 1");
        assertEq(vault2.remainder(), 50e8, "the other 50 units are carried, not lost");

        // 50 more drips: the carried 50 units count toward the next index units.
        for (uint256 i = 0; i < 50; i++) {
            vault2.claimRewardTokens();
        }
        // 150 new + 50 carried = 200 units over 100 shares: +2, remainder 0.
        assertEq(vault2.accumulated(), 3, "carried remainder joins the next claims");
        assertEq(vault2.remainder(), 0, "all 300 units credited");

        uint256 a = vault2.claim(ALICE);
        uint256 b = vault2.claim(BOB);
        assertEq(a, 180, "alice 60 shares x index 3");
        assertEq(b, 120, "bob 40 shares x index 3");
        assertEq(token2.balanceOf(address(vault2)), 0, "all 300 drip units paid out");

        console2.log("drip run payouts alice/bob", a, b);
    }
}
