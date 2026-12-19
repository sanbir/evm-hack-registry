// SPDX-License-Identifier: MIT
pragma solidity =0.8.9;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaderPoolV2.mintFungible
// pulls both deposits from msg.sender, the transfer Code4rena H-14 recommended.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo.sol";

// Patch verification for finding 42336 (arbitrary-from mintFungible).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding42336PatchTest is Test {
    /// Same attack, patched pool: mintFungible spends the exploit, not the victim,
    /// so the pull reverts and the victim keeps both deposits.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        TestToken nativeAsset = exploit.nativeAsset();
        TestToken foreignAsset = exploit.foreignAsset();
        Victim victim = exploit.victim();

        assertEq(nativeAsset.balanceOf(address(victim)), 100 ether, "setup: victim native");
        assertEq(foreignAsset.balanceOf(address(victim)), 100 ether, "setup: victim foreign");

        vm.expectRevert(bytes("ERC20: insufficient allowance"));
        exploit.run();

        assertEq(nativeAsset.balanceOf(address(victim)), 100 ether, "victim native intact");
        assertEq(foreignAsset.balanceOf(address(victim)), 100 ether, "victim foreign intact");
        assertEq(nativeAsset.balanceOf(address(exploit)), 0, "exploit native");
        assertEq(foreignAsset.balanceOf(address(exploit)), 0, "exploit foreign");

        emit log_named_uint("victim native left (wei)", nativeAsset.balanceOf(address(victim)));
        emit log_named_uint("victim foreign left (wei)", foreignAsset.balanceOf(address(victim)));
        emit log_named_uint("exploit native (wei)", nativeAsset.balanceOf(address(exploit)));
        emit log_named_uint("exploit foreign (wei)", foreignAsset.balanceOf(address(exploit)));
    }

    /// An honest LP can still mint fungible liquidity from their own balance and
    /// burn it back for the same 100 native + 100 foreign.
    function test_patched_honestMintAndBurnStillWork() public {
        TestToken nativeAsset = new TestToken("Vader", "VADER");
        TestToken foreignAsset = new TestToken("USD Coin", "USDC");
        VaderPoolV2 pool = new VaderPoolV2(false, IERC20(address(nativeAsset)));
        SynthFactory factory = new SynthFactory(address(pool));
        LPWrapper wrapper = new LPWrapper(address(pool));
        pool.initialize(ILPWrapper(address(wrapper)), ISynthFactory(address(factory)), address(this));
        pool.setTokenSupport(IERC20(address(foreignAsset)), true);
        pool.setFungibleTokenSupport(IERC20(address(foreignAsset)));

        address lpUser = address(0xBEEF);
        nativeAsset.mint(lpUser, 100 ether);
        foreignAsset.mint(lpUser, 100 ether);
        vm.startPrank(lpUser);
        nativeAsset.approve(address(pool), type(uint256).max);
        foreignAsset.approve(address(pool), type(uint256).max);
        uint256 liquidity =
            pool.mintFungible(IERC20(address(foreignAsset)), 100 ether, 100 ether, lpUser, lpUser);
        vm.stopPrank();

        IERC20Extended lp = wrapper.tokens(IERC20(address(foreignAsset)));
        assertEq(liquidity, 100 ether, "first mint liquidity");
        assertEq(lp.balanceOf(lpUser), liquidity, "LP minted to depositor");
        assertEq(nativeAsset.balanceOf(lpUser), 0, "native deposited");
        assertEq(foreignAsset.balanceOf(lpUser), 0, "foreign deposited");
        assertEq(nativeAsset.balanceOf(address(pool)), 100 ether, "pool holds native");
        assertEq(foreignAsset.balanceOf(address(pool)), 100 ether, "pool holds foreign");

        vm.startPrank(lpUser);
        IERC20(address(lp)).approve(address(pool), type(uint256).max);
        (uint256 amtNative, uint256 amtForeign) =
            pool.burnFungible(IERC20(address(foreignAsset)), liquidity, lpUser);
        vm.stopPrank();

        assertEq(amtNative, 100 ether, "native returned");
        assertEq(amtForeign, 100 ether, "foreign returned");
        assertEq(nativeAsset.balanceOf(lpUser), 100 ether, "lp native back");
        assertEq(foreignAsset.balanceOf(lpUser), 100 ether, "lp foreign back");
        assertEq(lp.balanceOf(lpUser), 0, "LP burned");

        emit log_named_uint("honest liquidity", liquidity);
        emit log_named_uint("honest native back (wei)", amtNative);
        emit log_named_uint("honest foreign back (wei)", amtForeign);
    }
}
