// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when the unmatched remainder
// of a partially matched short is below MIN_ASK_ETH, createLimitShort marks the Short
// Record FullyFilled instead of leaving it PartialFill with no short order (DittoETH's
// shipped fix sets incomingAsk.ercAmount = 0 in sellMatchAlgo). exitShort/liquidate
// check the linked short order only for PartialFill records, as LibSRUtil does.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/34174-h-04-partially-filled-short-records-created-without-a-short.sol";

// Patch verification for finding 34174 (DittoETH H-04).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/34174-h-04-partially-filled-short-records-created-without-a-short_exp.sol.
//
// Run offline: forge test --offline -vv
contract DittoPartialFillNoOrderPatchTest is Test {
    address internal constant LIQUIDATOR = address(0xBEEF);

    /// Same attack, patched code: the dust remainder no longer leaves a PartialFill
    /// record behind, so the exploit's own check that the record is stuck reverts.
    /// The same calls made directly give an exitable, liquidatable position.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("expected PartialFill status"));
        e.run();

        // Replay the exploit's calls step by step against the patched contract.
        Vulnerable v = new Vulnerable();
        v.placeBid(4 ether, 0.5 ether);
        uint16 shortOrderId = v.createLimitShort(1, 5 ether, 0.5 ether);
        assertEq(shortOrderId, 0, "dust remainder (0.5 ETH notional) is not listed");

        (uint88 ercDebt, uint88 collateral, Vulnerable.SR status) = v.shortRecords(address(this), 1);
        assertEq(uint256(status), uint256(Vulnerable.SR.FullyFilled), "SR is FullyFilled, not PartialFill");
        assertEq(ercDebt, 4 ether, "debt = matched 4 ETH");
        assertEq(collateral, 4 ether, "collateral = matched 4 ETH");

        // The harm is gone: the owner can exit with the same arguments the exploit used.
        v.exitShort(1, 0);
        (,, Vulnerable.SR afterExit) = v.shortRecords(address(this), 1);
        assertEq(uint256(afterExit), uint256(Vulnerable.SR.Closed), "owner exits the position");
    }

    /// A liquidator can close a dust-remainder position with no short order id.
    function test_patched_dustRemainderPositionIsLiquidatable() public {
        Vulnerable v = new Vulnerable();
        v.placeBid(4 ether, 0.5 ether);
        v.createLimitShort(1, 5 ether, 0.5 ether);

        vm.prank(LIQUIDATOR);
        v.liquidate(address(this), 1, 0);
        (,, Vulnerable.SR status) = v.shortRecords(address(this), 1);
        assertEq(uint256(status), uint256(Vulnerable.SR.Closed), "liquidator closes the position");
    }

    /// Remainders above the dust threshold behave as before: the short order is listed,
    /// the record stays PartialFill, a wrong order id is still rejected and the linked
    /// order lets the owner exit.
    function test_patched_aboveDustRemainderStillListedAndLinked() public {
        Vulnerable v = new Vulnerable();
        v.placeBid(1 ether, 1 ether);
        uint16 shortOrderId = v.createLimitShort(1, 3 ether, 1 ether);
        assertEq(shortOrderId, 1, "2 ETH remainder (2 ETH notional) is listed");

        (address addr, uint8 srId,, uint88 ercAmount,,) = v.shorts(shortOrderId);
        assertEq(addr, address(this), "order owned by the shorter");
        assertEq(srId, 1, "order linked to SR 1");
        assertEq(ercAmount, 2 ether, "order holds the 2 ETH remainder");

        (,, Vulnerable.SR status) = v.shortRecords(address(this), 1);
        assertEq(uint256(status), uint256(Vulnerable.SR.PartialFill), "SR stays PartialFill");

        vm.expectRevert(Vulnerable.InvalidShortOrder.selector);
        v.exitShort(1, 0);

        v.exitShort(1, shortOrderId);
        (,, Vulnerable.SR afterExit) = v.shortRecords(address(this), 1);
        assertEq(uint256(afterExit), uint256(Vulnerable.SR.Closed), "exit with the linked order succeeds");
    }
}
