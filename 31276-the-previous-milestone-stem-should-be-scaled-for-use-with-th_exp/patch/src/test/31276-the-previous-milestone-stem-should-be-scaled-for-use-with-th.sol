// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
contract BeanstalkSilo { int256 public milestoneStem; int256 public stalkEarnedPerSeason; int256 public currentSeason; int256 public milestoneSeason;
 function seedLegacy() external {milestoneStem=100;stalkEarnedPerSeason=1_000_000;currentSeason=2;milestoneSeason=1;milestoneStem=milestoneStem*1e6;} // FIX: the upgrade scales the legacy (truncated) milestone stem by 1e6 to the untruncated gauge-point precision.
 function stemTipForToken() external view returns(int256 tip){tip = milestoneStem + stalkEarnedPerSeason * (currentSeason - milestoneSeason); } // @> VULN: legacy truncated milestoneStem is added to untruncated gauge points without multiplying it by 1e6.
 function correctTip() external view returns(int256){return milestoneStem+stalkEarnedPerSeason*(currentSeason-milestoneSeason);} // reference: milestoneStem is already stored untruncated, so it is not scaled again
}
contract Exploit {BeanstalkSilo public silo;constructor(){silo=new BeanstalkSilo();}function run() external{silo.seedLegacy();int256 broken=silo.stemTipForToken();int256 correct=silo.correctTip();require(broken!=correct,"decimal mismatch absent");require(correct-broken==99_999_900,"wrong grown stalk loss");}}
