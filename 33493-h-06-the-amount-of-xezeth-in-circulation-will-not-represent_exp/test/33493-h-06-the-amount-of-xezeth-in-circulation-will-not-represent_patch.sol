// SPDX-License-Identifier: MIT
pragma solidity 0.8.19;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): xRenzoDeposit records the
// xezETH it mints and sends that amount with every sweep; xRenzoBridge.xReceive mints
// exactly that much ezETH on L1 (RestakeManager.depositETHForEzETH) instead of
// re-deriving it from the current L1 valuation. Everything else, including the
// Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/33493-h-06-the-amount-of-xezeth-in-circulation-will-not-represent.sol";

// Patch verification for finding 33493 (Renzo H-06, xezETH supply desyncs from ezETH backing).
// The control (the desync happens on the original code) is the PoC's own test,
// test/33493-h-06-the-amount-of-xezeth-in-circulation-will-not-represent_exp.sol.
//
// Run offline: cd 33493-h-06-the-amount-of-xezeth-in-circulation-will-not-represent_exp && forge test --offline -vv
contract XezETHBackingPatchTest is Test {
    address constant ALICE = address(0xA11CE);

    function _deployExploit() internal returns (Exploit) {
        // Same deployment as the Playground: the four audited contracts as helpers,
        // the Exploit proxies over them (L2 price 1.0, L1 valuation already 2.0).
        return new Exploit(
            address(new xRenzoDeposit()),
            address(new xRenzoBridge()),
            address(new XERC20()),
            address(new XERC20Lockbox())
        );
    }

    /// Same attack, patched contracts: the L1 locks as much ezETH as the L2 minted, so
    /// nothing is stranded and the PoC's own `require(stranded > 0, "no harm")` fails.
    function test_patched_exploitBlocked() public {
        Exploit exploit = _deployExploit();
        vm.deal(address(this), 3 ether);
        vm.expectRevert(bytes("no harm"));
        exploit.run{value: 3 ether}();

        // Replay the same steps by hand on the same deployment and check the backing.
        XERC20 xezETH = exploit.xezETH();
        MintableERC20 ezETH = exploit.ezETH();
        XERC20Lockbox lockbox = exploit.lockbox();
        xRenzoDeposit dep = exploit.deposit_();
        vm.deal(address(exploit.connext()), 1 ether); // messenger backs the delivered wETH

        vm.deal(ALICE, 1 ether);
        vm.startPrank(ALICE);
        exploit.wethL2().deposit{value: 1 ether}();
        exploit.wethL2().approve(address(dep), type(uint256).max);
        uint256 minted = dep.deposit(1 ether, 0, type(uint256).max);
        vm.stopPrank();
        assertEq(minted, 999000250000000000, "L2 minted at price 1.0");
        assertEq(dep.xezETHMintedSinceSweep(), minted, "L2 records the minted amount");

        vm.prank(address(exploit)); // the Exploit is the whitelisted sweeper
        dep.sweep();
        assertEq(dep.xezETHMintedSinceSweep(), 0, "counter reset by sweep");

        uint256 backing = ezETH.balanceOf(address(lockbox));
        emit log_named_decimal_uint("circulating xezETH", xezETH.totalSupply(), 18);
        emit log_named_decimal_uint("ezETH backing     ", backing, 18);
        assertEq(backing, minted, "lockbox backs the L2 xezETH 1:1");
        assertEq(xezETH.totalSupply(), minted, "circulating xezETH == backing");

        // Alice redeems her whole balance 1:1; nothing is stranded.
        vm.startPrank(ALICE);
        xezETH.approve(address(lockbox), type(uint256).max);
        lockbox.withdraw(minted);
        vm.stopPrank();
        assertEq(ezETH.balanceOf(ALICE), minted, "full 1:1 redemption");
        assertEq(xezETH.balanceOf(ALICE), 0, "no stranded xezETH");
        assertEq(ezETH.balanceOf(address(lockbox)), 0, "lockbox exactly emptied");
    }

    /// Honest flow with several deposits per batch: the counter accumulates, one sweep
    /// backs the whole batch, the L1 TVL receives the bridged ETH, and every holder
    /// redeems 1:1. A second batch starts from zero.
    function test_patched_batchedDepositsStayFullyBacked() public {
        Exploit exploit = _deployExploit();
        XERC20 xezETH = exploit.xezETH();
        MintableERC20 ezETH = exploit.ezETH();
        XERC20Lockbox lockbox = exploit.lockbox();
        xRenzoDeposit dep = exploit.deposit_();
        RestakeManagerStub rm = exploit.restakeManager();
        WETH wethL2 = exploit.wethL2();
        vm.deal(address(exploit.connext()), 10 ether);

        address bob = address(0xB0B);
        uint256 mintedA = _depositAs(ALICE, wethL2, dep, 1 ether);
        uint256 mintedB = _depositAs(bob, wethL2, dep, 2 ether);
        assertEq(dep.xezETHMintedSinceSweep(), mintedA + mintedB, "batch counter");

        uint256 tvlBefore = rm.totalTVL();
        uint256 swept = exploit.nextWETH().balanceOf(address(dep));
        vm.prank(address(exploit));
        dep.sweep();
        assertEq(rm.totalTVL(), tvlBefore + swept, "bridged ETH reaches the L1 TVL");
        assertEq(ezETH.balanceOf(address(lockbox)), mintedA + mintedB, "batch backed 1:1");
        assertEq(xezETH.totalSupply(), mintedA + mintedB, "no extra xezETH left on L1");

        // Second batch after the sweep
        uint256 mintedC = _depositAs(ALICE, wethL2, dep, 1 ether);
        assertEq(dep.xezETHMintedSinceSweep(), mintedC, "fresh counter");
        vm.prank(address(exploit));
        dep.sweep();
        assertEq(ezETH.balanceOf(address(lockbox)), mintedA + mintedB + mintedC, "both batches backed");

        _redeemAll(ALICE, xezETH, lockbox);
        _redeemAll(bob, xezETH, lockbox);
        assertEq(ezETH.balanceOf(ALICE), mintedA + mintedC, "alice 1:1");
        assertEq(ezETH.balanceOf(bob), mintedB, "bob 1:1");
        assertEq(ezETH.balanceOf(address(lockbox)), 0, "lockbox exactly emptied");
        assertEq(xezETH.totalSupply(), 0, "all xezETH redeemed");
    }

    function _depositAs(address user, WETH wethL2, xRenzoDeposit dep, uint256 amount) internal returns (uint256) {
        vm.deal(user, amount);
        vm.startPrank(user);
        wethL2.deposit{value: amount}();
        wethL2.approve(address(dep), amount);
        uint256 minted = dep.deposit(amount, 0, type(uint256).max);
        vm.stopPrank();
        return minted;
    }

    function _redeemAll(address user, XERC20 xezETH, XERC20Lockbox lockbox) internal {
        uint256 bal = xezETH.balanceOf(user);
        vm.startPrank(user);
        xezETH.approve(address(lockbox), bal);
        lockbox.withdraw(bal);
        vm.stopPrank();
    }

    receive() external payable {}
}
