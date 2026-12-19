// SPDX-License-Identifier: MIT
pragma solidity =0.8.9;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): mintSynth pulls the
// native deposit from msg.sender instead of the caller-supplied `from`, as H-13
// recommended. The four-argument selector is unchanged, so the Exploit still
// sends the same call.
import "../patch/src/test/42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo.sol";

// Patch verification for finding 42335 (VaderPoolV2.mintSynth pulls from an
// arbitrary `from`). The control (the attack succeeds on the original code) is
// the PoC's own test, test/42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Vader42335PatchTest is Test {
    /// Same attack, patched pool: mintSynth pulls from the attacker, who holds 0
    /// VADER, so the call reverts and the victim keeps the 10 VADER.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        TestToken nativeAsset = exploit.nativeAsset();
        Victim victim = exploit.victim();
        VaderPoolV2 pool = exploit.pool();

        assertEq(nativeAsset.balanceOf(address(victim)), 10 ether, "setup: victim holds 10 VADER");
        assertEq(nativeAsset.balanceOf(address(exploit)), 0, "setup: attacker holds 0 VADER");
        assertEq(nativeAsset.balanceOf(address(pool)), 100 ether, "setup: pool holds the seed");
        assertEq(nativeAsset.allowance(address(victim), address(pool)), type(uint256).max, "setup: victim approved");

        vm.expectRevert();
        exploit.run();

        assertEq(nativeAsset.balanceOf(address(victim)), 10 ether, "victim native not pulled");
        assertEq(nativeAsset.balanceOf(address(pool)), 100 ether, "pool native unchanged");
        assertEq(nativeAsset.balanceOf(address(exploit)), 0, "attacker holds no native");
        assertEq(exploit.minted(), 0, "no synth recorded");
        assertEq(address(exploit.factory().synths(IERC20(address(exploit.foreignAsset())))), address(0), "synth not created");
    }

    /// An honest user can still mint a synth from their own native deposit, and a
    /// third party cannot spend that user's approval by naming them as `from`.
    function test_patched_honestMintSynthStillWorks() public {
        TestToken nativeAsset = new TestToken("Vader", "VADER");
        TestToken foreignAsset = new TestToken("USD Coin", "USDC");
        VaderPoolV2 pool = new VaderPoolV2(false, IERC20(address(nativeAsset)));
        SynthFactory factory = new SynthFactory(address(pool));
        LPWrapper wrapper = new LPWrapper(address(pool));
        pool.initialize(ILPWrapper(address(wrapper)), ISynthFactory(address(factory)), address(this));
        pool.setTokenSupport(IERC20(address(foreignAsset)), true);
        pool.setFungibleTokenSupport(IERC20(address(foreignAsset)));

        address seeder = address(0x5EED);
        nativeAsset.mint(seeder, 100 ether);
        foreignAsset.mint(seeder, 100 ether);
        vm.startPrank(seeder);
        nativeAsset.approve(address(pool), type(uint256).max);
        foreignAsset.approve(address(pool), type(uint256).max);
        pool.mintFungible(IERC20(address(foreignAsset)), 100 ether, 100 ether, seeder, seeder);
        vm.stopPrank();

        address user = address(0xBEEF);
        address stranger = address(0xA11CE);
        nativeAsset.mint(user, 10 ether);
        vm.prank(user);
        nativeAsset.approve(address(pool), type(uint256).max);

        vm.prank(stranger);
        vm.expectRevert();
        pool.mintSynth(IERC20(address(foreignAsset)), 10 ether, user, stranger);
        assertEq(nativeAsset.balanceOf(user), 10 ether, "stranger cannot pull the user's approval");

        vm.prank(user);
        uint256 minted = pool.mintSynth(IERC20(address(foreignAsset)), 10 ether, user, user);

        Synth synth = Synth(address(factory.synths(IERC20(address(foreignAsset)))));
        assertEq(minted, 8264462809917355371, "honest mint amount");
        assertEq(nativeAsset.balanceOf(user), 0, "user spent own native");
        assertEq(IERC20(address(synth)).balanceOf(user), minted, "user received the synth");
        assertEq(nativeAsset.balanceOf(address(pool)), 110 ether, "pool received the deposit");
        assertEq(IERC20(address(synth)).balanceOf(stranger), 0, "stranger received nothing");
    }
}
