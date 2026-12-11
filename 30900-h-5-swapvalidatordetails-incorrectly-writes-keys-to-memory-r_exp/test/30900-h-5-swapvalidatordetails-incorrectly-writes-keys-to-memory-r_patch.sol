// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ValidatorDetails.swapValidatorDetails
// writes the shifted 16-byte tail (key+0x30) before the first 32 bytes (key+0x20), for both
// keys, so part1 overwrites the tail's zero padding. This is the order Rio shipped. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/30900-h-5-swapvalidatordetails-incorrectly-writes-keys-to-memory-r.sol";

// Patch verification for finding 30900 (Rio swapValidatorDetails zeroes bytes 16..31 of BLS keys).
// The control (the keys are corrupted and 64 ETH is locked on the original code) is the PoC's own
// test, test/30900-h-5-swapvalidatordetails-incorrectly-writes-keys-to-memory-r_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding30900PatchTest is Test {
    bytes32 internal constant PART1 = 0x95cfcb859956953f9834f8b14cdaa939e472a2b5d0471addbe490b97ed99c6eb;
    bytes32 internal constant PART2 = bytes32(bytes16(0x8af94bc3ba4d4bfa93d087d522e4b78d));
    bytes32 internal constant PART1B = 0xaabbccddeeff00112233445566778899aabbccddeeff00112233445566778899;
    bytes32 internal constant PART2B = bytes32(bytes16(0x0123456789abcdeffedcba9876543210));

    bytes internal constant KEY1 =
        hex"95cfcb859956953f9834f8b14cdaa939e472a2b5d0471addbe490b97ed99c6eb8af94bc3ba4d4bfa93d087d522e4b78d";
    bytes internal constant KEY2 =
        hex"aabbccddeeff00112233445566778899aabbccddeeff001122334455667788990123456789abcdeffedcba9876543210";

    /// Same run, patched ValidatorDetails: the swapped keys come back intact, so the
    /// exploit's check that bytes 16..31 are zero fails and no ETH is deposited.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ValidatorDetails details = e.details();
        BeaconDeposit beacon = e.beacon();
        Eth eth = e.eth();

        vm.expectRevert(bytes("middle"));
        e.run();

        // The run was rolled back: nothing deposited to a broken pubkey, nothing locked.
        assertEq(beacon.locked(), 0, "nothing locked");
        assertEq(eth.balanceOf(address(beacon)), 0, "beacon holds no ETH");
        assertEq(e.withdrawn(), 0, "no withdrawal recorded");

        // The swap the exploit relies on now loads both keys exactly as stored.
        details.storeKey(1, 0, PART1, PART2);
        details.storeKey(1, 1, PART1B, PART2B);
        details.swapValidatorDetails(1, 0, 1);
        bytes memory k1 = details.corruptedKey1();
        assertEq(k1.length, 48, "len");
        assertEq(keccak256(k1), keccak256(KEY1), "key 1 intact");
        assertEq(keccak256(details.corruptedKey2()), keccak256(KEY2), "key 2 intact");
        assertEq(uint8(k1[16]), 0xe4, "byte 16 kept (was zeroed)");
        assertEq(uint8(k1[31]), 0xeb, "byte 31 kept (was zeroed)");
    }

    /// An honest operator: keys swapped by the patched code are deposited to and withdrawn
    /// with the real 48-byte keys, so the full 64 ETH comes back.
    function test_patched_swappedKeysDepositAndWithdraw() public {
        Eth eth = new Eth();
        ValidatorDetails details = new ValidatorDetails();
        BeaconDeposit beacon = new BeaconDeposit(eth);

        details.storeKey(1, 0, PART1, PART2);
        details.storeKey(1, 1, PART1B, PART2B);
        details.swapValidatorDetails(1, 0, 1);

        eth.mint(address(this), 64 ether);
        eth.approve(address(beacon), 64 ether);
        beacon.deposit(details.corruptedKey1());
        beacon.deposit(details.corruptedKey2());
        assertEq(beacon.locked(), 64 ether, "64 deposited");

        uint256 got = beacon.withdraw(KEY1);
        assertEq(got, 32 ether, "real key 1 withdraws 32");
        got += beacon.withdraw(KEY2);

        assertEq(got, 64 ether, "real keys withdraw 64");
        assertEq(beacon.locked(), 0, "nothing left locked");
        assertEq(eth.balanceOf(address(beacon)), 0, "beacon empty");
        assertEq(eth.balanceOf(address(this)), 64 ether, "operator recovered 64");
    }

    /// The empty-key guard still runs before any key is written.
    function test_patched_emptyKeyStillReverts() public {
        ValidatorDetails details = new ValidatorDetails();
        details.storeKey(1, 0, PART1, PART2);
        vm.expectRevert(bytes("empty"));
        details.swapValidatorDetails(1, 0, 1);
    }
}
