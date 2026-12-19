// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import "../patch/src/src/reserve/target/p1/StRSRVotes.sol";
import "../patch/src/src/reserve/target/poc/PoCEnv.sol";
import "../patch/src/test/27332-h-02-a-new-era-might-be-triggered-despite-a-significant-valu.sol";

/// @notice Patched StRSRP1: seizeRSR begins a new era only when the stake pool is empty.
///         The control is test_small_seizure_wipes_large_staked_position on the original source.
contract PoC_27332_Patch is Test {
    function _deploy() internal returns (StRSRP1Votes stRSR, MiniRSR rsr, Staker victim) {
        rsr = new MiniRSR();
        PoCMain32 main = new PoCMain32(IERC20(address(rsr)), address(this));
        StRSRP1Votes impl = new StRSRP1Votes();
        bytes memory initData = abi.encodeWithSignature(
            "init(address,string,string,uint48,uint192,uint192)",
            address(main),
            "Staked RSR",
            "stRSR",
            uint48(1209600),
            uint192(0),
            uint192(0)
        );
        stRSR = StRSRP1Votes(address(new ERC1967Proxy(address(impl), initData)));
        victim = new Staker();
        rsr.mint(address(victim), 2 ether);
    }

    /// Same sequence as the PoC: a near-cap seizure, a second stake, then a 10% seizure.
    /// The era stays put and the stRSR balance survives. Exploit.run() then reverts on its
    /// own "wipe happened" check.
    function test_patched_exploitBlocked() public {
        (StRSRP1Votes stRSR, MiniRSR rsr, Staker victim) = _deploy();
        uint256 eraBefore = stRSR.currentEra();

        victim.approveAndStake(IERC20(address(rsr)), address(stRSR), 1 ether);
        stRSR.seizeRSR(1 ether - 1_050_000_000);
        assertEq(stRSR.currentEra(), eraBefore, "no era reset after the large seizure");

        victim.approveAndStake(IERC20(address(rsr)), address(stRSR), 1 ether);
        uint256 victimStake = stRSR.balanceOf(address(victim));
        assertGt(victimStake, 1e26, "victim holds a large position");
        assertEq(stRSR.totalSupply(), victimStake, "victim owns the whole era");

        uint256 rsrHeld = rsr.balanceOf(address(stRSR));
        assertGt(rsrHeld, 0.9 ether, "significant RSR still backs the pool");
        uint256 secondSeizure = rsrHeld / 10;
        stRSR.seizeRSR(secondSeizure);

        uint256 rsrAfter = rsr.balanceOf(address(stRSR));
        assertEq(stRSR.currentEra(), eraBefore, "era was not advanced");
        assertEq(stRSR.balanceOf(address(victim)), victimStake, "victim kept their stRSR");
        assertEq(stRSR.totalSupply(), victimStake, "supply was not wiped");
        assertGt(rsrAfter, (rsrHeld * 8) / 10, "most of the RSR backing remains");
        assertLt(rsrAfter, rsrHeld, "the 10% seizure still transferred RSR");

        emit log_named_uint("victim stRSR", victimStake);
        emit log_named_uint("era", stRSR.currentEra());
        emit log_named_uint("rsr before 10pct", rsrHeld);
        emit log_named_uint("rsr after 10pct", rsrAfter);
        emit log_named_uint("stakeRSR after", stRSR.getStakeRSR());

        Exploit exploit = new Exploit();
        vm.expectRevert(abi.encodeWithSignature("Error(string)", "era-reset wipe not demonstrated"));
        exploit.run();
    }

    /// Honest stake, a seizure that stays under the cap, an unstake, and a seizure that
    /// actually empties the pool (that one still starts a new era).
    function test_patched_stakeSeizureAndEmptyPool() public {
        (StRSRP1Votes stRSR, MiniRSR rsr, Staker victim) = _deploy();
        uint256 era = stRSR.currentEra();

        victim.approveAndStake(IERC20(address(rsr)), address(stRSR), 1 ether);
        assertEq(stRSR.balanceOf(address(victim)), 1 ether, "1 RSR mints 1 stRSR at rate 1");
        assertEq(uint256(stRSR.exchangeRate()), 1e18, "exchange rate starts at 1");

        stRSR.seizeRSR(0.1 ether);
        assertEq(stRSR.currentEra(), era, "a 10% seizure under the cap does not reset");
        assertEq(stRSR.balanceOf(address(victim)), 1 ether, "stRSR balance unchanged");
        uint256 stakeAfter = stRSR.getStakeRSR();
        assertLt(stakeAfter, 1 ether, "stake RSR decreased");
        assertGt(stakeAfter, 0.8 ether, "most stake RSR remains");

        vm.prank(address(victim));
        stRSR.unstake(0.4 ether);
        assertEq(stRSR.balanceOf(address(victim)), 0.6 ether, "unstake burns the requested stRSR");
        assertEq(stRSR.currentEra(), era, "unstake does not reset the era");

        uint256 left = rsr.balanceOf(address(stRSR));
        stRSR.seizeRSR(left);
        assertGt(stRSR.currentEra(), era, "an empty stake pool still starts a new era");
        assertEq(stRSR.totalSupply(), 0, "no stakes remain");
        assertEq(stRSR.balanceOf(address(victim)), 0, "the remaining balance is cleared");
        assertEq(stRSR.getStakeRSR(), 0, "no RSR left backing stakes");

        emit log_named_uint("stakeRSR after modest seize", stakeAfter);
        emit log_named_uint("era after empty seize", stRSR.currentEra());
    }
}
