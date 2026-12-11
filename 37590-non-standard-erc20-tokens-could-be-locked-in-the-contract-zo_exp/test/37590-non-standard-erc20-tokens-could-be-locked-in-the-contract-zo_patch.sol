// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardDistributor.withdrawReward
// pays the owner with SafeERC20.safeTransfer instead of IERC20.transfer + require(success),
// as the Zokyo finding recommends. Everything else is the vulnerable file byte for byte,
// including the Exploit and the run it performs.
import "../patch/src/test/37590-non-standard-erc20-tokens-could-be-locked-in-the-contract-zo.sol";

// Patch verification for finding 37590 (non-standard ERC20 reward tokens locked in the contract).
// The control (the tokens stay locked on the original code) is the PoC's own test,
// test/37590-non-standard-erc20-tokens-could-be-locked-in-the-contract-zo_exp.sol.
//
// Run offline: forge test --offline -vv
contract NonStandardRewardLockPatchTest is Test {
    address internal constant OWNER = 0x0000000000000000000000000000000000000B0b;
    uint256 internal constant AMOUNT = 1000 ether;

    /// Same run, patched distributor: the no-return token's withdrawReward now pays the owner,
    /// so the run's own check that the claim stays blocked fails and the whole run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        NoReturnToken noReturn = e.noReturn();
        address distStuck = address(e.distStuck());

        vm.expectRevert(bytes("no-return claim paid"));
        e.run();

        // Nothing is locked: the run rolled back, and the same claim now goes through.
        assertEq(noReturn.balanceOf(distStuck), 0, "nothing parked in the distributor");
        noReturn.mint(address(this), AMOUNT);
        noReturn.transfer(distStuck, AMOUNT);
        e.distStuck().withdrawReward(AMOUNT);
        assertEq(noReturn.balanceOf(OWNER), AMOUNT, "owner received the 1000 no-return tokens");
        assertEq(noReturn.balanceOf(distStuck), 0, "distributor emptied");
    }

    /// A no-return (USDT-style) reward token is paid out in full by the patched withdrawReward.
    function test_patched_noReturnTokenPaysTheOwner() public {
        NoReturnToken token = new NoReturnToken();
        RewardDistributor dist = new RewardDistributor(address(token), OWNER);
        token.mint(address(this), AMOUNT);
        token.transfer(address(dist), AMOUNT);

        dist.withdrawReward(AMOUNT);

        assertEq(token.balanceOf(OWNER), AMOUNT, "owner received 1000");
        assertEq(token.balanceOf(address(dist)), 0, "distributor emptied");
    }

    /// A standard token that returns true still works exactly as before.
    function test_patched_standardTokenPaysTheOwner() public {
        StandardToken token = new StandardToken();
        RewardDistributor dist = new RewardDistributor(address(token), OWNER);
        token.mint(address(this), AMOUNT);
        token.transfer(address(dist), AMOUNT);

        dist.withdrawReward(AMOUNT);

        assertEq(token.balanceOf(OWNER), AMOUNT, "owner received 1000");
        assertEq(token.balanceOf(address(dist)), 0, "distributor emptied");
    }

    /// A false return is still a failure: asking for the credited 1000 when only 900 of the fee
    /// token arrived reverts, and withdrawing the 900 actually held pays the owner (net of the fee).
    function test_patched_falseReturnStillReverts() public {
        FeeToken token = new FeeToken();
        RewardDistributor dist = new RewardDistributor(address(token), OWNER);
        token.mint(address(this), AMOUNT);
        token.approve(address(dist), AMOUNT);
        dist.deposit(AMOUNT);
        assertEq(dist.credited(), AMOUNT, "credited 1000");
        assertEq(token.balanceOf(address(dist)), 900 ether, "900 arrived");

        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(token)));
        dist.withdrawReward(AMOUNT);
        assertEq(token.balanceOf(address(dist)), 900 ether, "nothing moved on the false return");

        dist.withdrawReward(900 ether);
        assertEq(token.balanceOf(address(dist)), 0, "distributor emptied");
        assertEq(token.balanceOf(OWNER), 810 ether, "owner received 900 minus the 10% fee");
    }
}
