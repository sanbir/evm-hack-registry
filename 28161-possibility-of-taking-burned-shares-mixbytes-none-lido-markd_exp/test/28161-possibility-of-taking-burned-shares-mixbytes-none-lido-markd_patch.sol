// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): processLidoOracleReport
// burns at most maxBurnAmountPerRunBasisPoints (4) of total shares, cover first,
// and leaves the rest requested. That is the quota Lido shipped in commit 3d6a3f5.
// Everything else is the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, Lido, SelfOwnedStETHBurner} from
    "../patch/src/test/28161-possibility-of-taking-burned-shares-mixbytes-none-lido-markd.sol";

// Patch verification for finding 28161 (uncapped stETH share burn).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/28161-possibility-of-taking-burned-shares-mixbytes-none-lido-markd_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding28161PatchTest is Test {
    /// Same attack, patched burner: the report burns 440 shares, the deposit is worth
    /// 100040, and the exploit's own `require(shareValue == 122222)` reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.lido().balanceOf(address(e)), 0, "setup: no stETH");
        assertEq(e.burner().coverSharesBurnRequested(), 200_000, "setup: 200000 requested");
        assertEq(e.burner().maxBurnAmountPerRunBasisPoints(), 4, "setup: 4 bps");
        assertEq(e.lido().totalShares(), 1_000_000, "setup: pool shares");
        assertEq(e.lido().shares(address(e.burner())), 200_000, "setup: burner shares");

        vm.deal(address(this), 100_000);
        vm.expectRevert(bytes("worth 122222"));
        e.run{value: 100_000}();

        assertEq(e.lido().balanceOf(address(e)), 0, "searcher still holds no stETH");
        assertEq(e.lido().shares(address(e)), 0, "searcher minted nothing that stuck");
        assertEq(e.kept(), 0, "nothing kept");
        assertEq(e.shareValue(), 0, "no recorded value");
        assertEq(e.burner().coverSharesBurnRequested(), 200_000, "request unchanged");
        assertEq(e.burner().totalCoverSharesBurnt(), 0, "nothing burnt");
        assertEq(e.lido().totalShares(), 1_000_000, "pool shares unchanged");
        assertEq(e.lido().totalPooledEther(), 1_000_000, "pooled ether unchanged");
        assertEq(e.lido().shares(address(e.burner())), 200_000, "burner shares unchanged");
        console2.log("reverted worth 122222; request still", e.burner().coverSharesBurnRequested());
    }

    /// A request under the 4 bps quota still burns in full on one report.
    function test_patched_requestUnderTheCapBurnsInFull() public {
        Lido lido = new Lido();
        SelfOwnedStETHBurner burner = new SelfOwnedStETHBurner(address(lido));
        lido.setBurner(address(burner));
        lido.setOracle(address(this));
        assertEq(burner.maxBurnAmountPerRunBasisPoints(), 4, "quota");
        assertEq(lido.totalShares() * 4 / 10000, 400, "cap on 1000000");

        lido.seed(address(burner), 100);
        burner.seedRequested(100);
        burner.processLidoOracleReport(0, 0, 0);

        assertEq(burner.totalCoverSharesBurnt(), 100, "100 burned");
        assertEq(burner.coverSharesBurnRequested(), 0, "request cleared");
        assertEq(lido.shares(address(burner)), 0, "burner shares gone");
        assertEq(lido.totalShares(), 999_900, "total shares reduced by 100");

        burner.processLidoOracleReport(0, 0, 0);
        assertEq(burner.totalCoverSharesBurnt(), 100, "empty queue burns nothing more");
        console2.log("under cap burned", burner.totalCoverSharesBurnt());
    }

    /// The attack-shaped report burns 440, leaves 199560 requested, and the fresh
    /// deposit is worth 100040. The next report continues the queue.
    function test_patched_overCapLeavesTheRemainder() public {
        Lido lido = new Lido();
        SelfOwnedStETHBurner burner = new SelfOwnedStETHBurner(address(lido));
        lido.setBurner(address(burner));
        lido.setOracle(address(this));
        lido.seed(address(burner), 200_000);
        burner.seedRequested(200_000);

        vm.deal(address(this), 100_000);
        lido.submit{value: 100_000}();
        assertEq(lido.shares(address(this)), 100_000, "100000 shares at rate 1");

        burner.processLidoOracleReport(0, 0, 0);

        assertEq(burner.totalCoverSharesBurnt(), 440, "4 bps of 1100000");
        assertEq(burner.coverSharesBurnRequested(), 199_560, "remainder stays requested");
        assertEq(lido.shares(address(burner)), 199_560, "burner shares");
        assertEq(lido.totalShares(), 1_099_560, "shares after the burn");
        assertEq(lido.totalPooledEther(), 1_100_000, "pooled ether unchanged");
        assertEq(lido.balanceOf(address(this)), 100_040, "deposit worth 100040");
        assertEq(lido.balanceOf(address(this)) - 100_000, 40, "excess is 40");

        burner.processLidoOracleReport(0, 0, 0);
        assertEq(burner.totalCoverSharesBurnt(), 440 + 439, "second report burns 439");
        assertEq(burner.coverSharesBurnRequested(), 200_000 - 440 - 439, "remainder after two reports");
        console2.log("first burn", uint256(440));
        console2.log("deposit value", uint256(100_040));
        console2.log("second burn", uint256(439));
    }

    /// Cover takes the quota before non-cover. A non-cover-only request is capped too.
    function test_patched_coverIsFilledBeforeNonCover() public {
        Lido lido = new Lido();
        SelfOwnedStETHBurner burner = new SelfOwnedStETHBurner(address(lido));
        lido.setBurner(address(burner));
        lido.setOracle(address(this));
        lido.seed(address(burner), 1_100);
        burner.seedRequested(100);
        vm.store(address(burner), bytes32(uint256(1)), bytes32(uint256(1_000)));

        burner.processLidoOracleReport(0, 0, 0);

        assertEq(burner.totalCoverSharesBurnt(), 100, "cover filled first");
        assertEq(burner.coverSharesBurnRequested(), 0, "cover cleared");
        assertEq(burner.totalNonCoverSharesBurnt(), 300, "non-cover takes the rest of 400");
        assertEq(burner.nonCoverSharesBurnRequested(), 700, "non-cover remainder");
        assertEq(lido.shares(address(burner)), 700, "400 shares burned");

        Lido lido2 = new Lido();
        SelfOwnedStETHBurner burner2 = new SelfOwnedStETHBurner(address(lido2));
        lido2.setBurner(address(burner2));
        lido2.setOracle(address(this));
        lido2.seed(address(burner2), 1_000);
        vm.store(address(burner2), bytes32(uint256(1)), bytes32(uint256(1_000)));

        burner2.processLidoOracleReport(0, 0, 0);

        assertEq(burner2.totalCoverSharesBurnt(), 0, "no cover");
        assertEq(burner2.totalNonCoverSharesBurnt(), 400, "non-cover capped at 400");
        assertEq(burner2.nonCoverSharesBurnRequested(), 600, "non-cover remainder");
        assertEq(lido2.shares(address(burner2)), 600, "burner shares");
        console2.log("mixed non-cover burned", burner.totalNonCoverSharesBurnt());
        console2.log("non-cover only burned", burner2.totalNonCoverSharesBurnt());
    }
}
