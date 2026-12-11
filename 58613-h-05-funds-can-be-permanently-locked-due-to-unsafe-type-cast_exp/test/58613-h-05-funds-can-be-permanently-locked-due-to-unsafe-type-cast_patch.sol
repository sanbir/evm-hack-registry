// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingManager._distributeStake
// requires amount <= type(uint64).max before casting it for L1Write.sendTokenDelegate, the
// bound check Kinetiq put in front of its uint64 L1 casts. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast.sol";

// Patch verification for finding 58613 (Kinetiq H-05, unsafe uint256 -> uint64 cast).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast_exp.sol.
//
// Run offline: forge test --offline -vv
contract KinetiqUnsafeCastPatchTest is Test {
    uint256 constant OVERSIZED = uint256(type(uint64).max) + 1;

    /// Same attack, patched manager: the oversized stake reverts instead of minting
    /// full kHYPE against a 0 delegation, so no HYPE is stranded on the manager.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakingManager m = e.manager();
        KHYPE k = e.kHYPE();
        L1Write l1 = e.l1Write();
        uint256 callerBefore = address(this).balance;

        vm.expectRevert(bytes("Amount exceeds uint64 max"));
        e.run{value: OVERSIZED}();

        assertEq(address(this).balance, callerBefore, "stake returned to the caller");
        assertEq(address(m).balance, 0, "no HYPE stranded on the manager");
        assertEq(k.totalSupply(), 0, "no kHYPE minted");
        assertEq(m.totalStaked(), 0, "nothing booked as staked");
        assertEq(l1.delegateCalls(), 0, "no zero delegation sent");
    }

    /// Honest stakes still work: a normal stake and the largest stake that fits in
    /// uint64 are delegated in full and mint the matching kHYPE.
    function test_patched_stakeDelegatesFullAmount() public {
        KHYPE k = new KHYPE();
        L1Write l1 = new L1Write();
        StakingManager m = new StakingManager(k, l1, address(0xA11));

        m.stake{value: 1 ether}();
        assertEq(uint256(l1.lastAmount()), 1 ether, "1 ether delegated");
        assertEq(l1.lastValidator(), address(0xA11), "to the current validator");
        assertEq(k.balanceOf(address(this)), 1 ether, "1 kHYPE minted");

        uint256 maxFit = uint256(type(uint64).max);
        m.stake{value: maxFit}();
        assertEq(uint256(l1.lastAmount()), maxFit, "type(uint64).max delegated in full");
        assertEq(k.balanceOf(address(this)), 1 ether + maxFit, "kHYPE matches both stakes");
        assertEq(m.totalStaked(), 1 ether + maxFit, "totalStaked matches");
        assertEq(l1.delegateCalls(), 2, "two delegations");
    }

    receive() external payable {}
}
