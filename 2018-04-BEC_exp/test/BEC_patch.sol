// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the BEC (BeautyChain) batchOverflow, April 2018.
//
// The fix (patch/fix.diff): batchTransfer() computes the batch total with
// `uint256(cnt).mul(_value)` (SafeMath, already in the contract) instead of a bare
// `uint256(cnt) * _value`. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/BecToken.sol) compiled with the on-chain contract's exact
// compiler settings (v0.4.19, optimizer off); it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2018-04-BEC_exp --match-path test/BEC_patch.sol -vv

interface IBecToken {
    function balanceOf(address account) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address to, uint256 value) external returns (bool);
    function batchTransfer(address[] calldata _receivers, uint256 _value) external returns (bool);
}

contract BECPatchTest is Test {
    IBecToken constant BEC = IBecToken(0xC5d105E63711398aF9bbff092d4B6769C82F793D);
    address constant ATTACKER1 = 0xb4D30Cac5124b46C2Df0CF3e3e1Be05f42119033;
    address constant ATTACKER2 = 0x0e823fFE018727585EaF5Bc769Fa80472F76C3d7;
    uint256 constant MINT = type(uint256).max / 2 + 1; // 2^255
    string constant PATCHED_RUNTIME = "patch/runtime/0xc5d105e63711398af9bbff092d4b6769c82f793d.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 5_483_642);
        vm.label(address(BEC), "BecToken");
    }

    function _applyPatch() internal {
        vm.etch(address(BEC), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _receivers() internal pure returns (address[] memory r) {
        r = new address[](2);
        r[0] = ATTACKER1;
        r[1] = ATTACKER2;
    }

    /// Control: on the original code the overflowed total mints 2^255 BEC to each receiver.
    function test_vulnerable_overflowMintsFromNothing() public {
        assertEq(BEC.balanceOf(ATTACKER1), 0);
        assertEq(BEC.balanceOf(ATTACKER2), 0);
        vm.prank(ATTACKER1);
        BEC.batchTransfer(_receivers(), MINT);
        emit log_named_uint("vulnerable: attacker1 BEC wei", BEC.balanceOf(ATTACKER1));
        emit log_named_uint("vulnerable: attacker2 BEC wei", BEC.balanceOf(ATTACKER2));
        assertEq(BEC.balanceOf(ATTACKER1), MINT, "attacker1 minted 2^255");
        assertEq(BEC.balanceOf(ATTACKER2), MINT, "attacker2 minted 2^255");
    }

    /// The patched contract: the same call reverts in SafeMath.mul and nothing is minted.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supply = BEC.totalSupply();
        vm.prank(ATTACKER1);
        vm.expectRevert(bytes("")); // SafeMath assert -> invalid opcode, no revert data
        BEC.batchTransfer(_receivers(), MINT);
        emit log_named_uint("patched: attacker1 BEC wei", BEC.balanceOf(ATTACKER1));
        emit log_named_uint("patched: attacker2 BEC wei", BEC.balanceOf(ATTACKER2));
        assertEq(BEC.balanceOf(ATTACKER1), 0, "attacker1 still holds 0 BEC");
        assertEq(BEC.balanceOf(ATTACKER2), 0, "attacker2 still holds 0 BEC");
        assertEq(BEC.totalSupply(), supply, "totalSupply unchanged");
    }

    /// The patch keeps the airdrop helper working: an honest batch debits the sender
    /// exactly cnt * _value and credits each receiver _value; an unfunded batch still fails.
    function test_patched_batchTransferStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address[] memory r = new address[](3);
        r[0] = makeAddr("bob");
        r[1] = makeAddr("carol");
        r[2] = makeAddr("dave");

        // Give alice 1000 BEC by writing her `balances` entry (the fork state only holds
        // the slots the PoC touches, so no real holder balance is available).
        deal(address(BEC), alice, 1000 ether);
        assertEq(BEC.balanceOf(alice), 1000 ether);

        vm.prank(alice);
        assertTrue(BEC.batchTransfer(r, 100 ether));
        assertEq(BEC.balanceOf(alice), 700 ether, "alice debited 3 x 100");
        for (uint256 i; i < r.length; i++) {
            assertEq(BEC.balanceOf(r[i]), 100 ether, "receiver credited 100");
        }

        // More than the balance still fails (SafeMath.sub / balance check), as before.
        vm.prank(alice);
        vm.expectRevert();
        BEC.batchTransfer(r, 300 ether);
        assertEq(BEC.balanceOf(alice), 700 ether, "failed batch moves nothing");
    }
}
