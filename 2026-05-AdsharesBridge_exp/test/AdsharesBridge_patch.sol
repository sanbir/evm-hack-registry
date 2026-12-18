// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";

// Patch verification for the Adshares bridge (May 2026) fake-wrap mint.
//
// The fix (patch/fix.diff): WrappedADS.wrapTo() records the first minter's submission of
// (account, amount, from, txid) and mints nothing; the wrap executes only when a DIFFERENT
// minter submits the identical deposit, and each native txid can mint once. addMinter() is
// overridden to onlyOwner so a single minter key cannot appoint its own second confirmer.
// The patched runtime in patch/runtime/<address>.hex is patch/src/WrappedADS.sol compiled with
// the on-chain settings (solc 0.5.17, optimizer 100,000 runs) by crypto-training's
// scripts/build-poc-patch.mjs; it is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2026-05-AdsharesBridge_exp -vv

interface IWrappedADSPatched {
    function balanceOf(address account) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function minterAllowance(address minter) external view returns (uint256);
    function isMinter(address account) external view returns (bool);
    function wrapTo(address account, uint256 amount, uint64 from, uint64 txid) external returns (bool);
    function addMinter(address account) external;
}

contract AdsharesBridgePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xcfcecfe2bd2fed07a9145222e8a7ad9cf1ccd22a.hex";

    IWrappedADSPatched constant WADS = IWrappedADSPatched(0xcfcEcFe2bD2FED07A9145222E8a7ad9Cf1Ccd22A);
    address constant BRIDGE_MINTER = 0xF54aF6D4d18C8d61F504E530C127eaa05E011414; // compromised minter
    address constant RECIPIENT = 0x63e22Ce9Bde9bb8892a447258abfCaa4142f001B;
    // Real roles at the fork block, not captured by the sparse anvil state:
    // second minter (MinterAdded at block 24,670,228) and the owner (OwnerAdded at deploy).
    address constant SECOND_MINTER = 0xBeF02C340baFa275C1e133E2bf1017D9fc45F1b4;
    address constant OWNER = 0xb6fe3854A85dC6c2A873f2B6BbD43A36C74CAE1f;
    uint256 constant OWNERS_SLOT = 8; // OwnerRole._owners.bearer
    uint256 constant MINTERS_SLOT = 9; // MinterRole._minters.bearer

    // The three fabricated wraps from the attack txs (same values as test/AdsharesBridge_exp.sol).
    uint64 constant FAKE_NATIVE_FROM = 0x000300000025ab2b;
    uint64 constant FAKE_TXID_1 = 0x00030000b8460001;
    uint64 constant FAKE_TXID_2 = 0x00030000b8470001;
    uint64 constant FAKE_TXID_3 = 0x00030000b8490001;
    uint256 constant FIRST_FAKE_MINT = 9_999_993_317_172_301;
    uint256 constant SECOND_FAKE_MINT = 9_999_993_317_172_301;
    uint256 constant THIRD_FAKE_MINT = 99_999_994_319_920_782;
    uint256 constant TOTAL_FAKE_MINT = 119_999_980_954_265_384;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25030408);
        vm.label(address(WADS), "Wrapped ADS");
        vm.label(BRIDGE_MINTER, "Compromised Minter");
        vm.label(SECOND_MINTER, "Second Minter");
        vm.label(OWNER, "Owner");
        vm.label(RECIPIENT, "Beneficiary");
    }

    function _applyPatch() internal {
        vm.etch(address(WADS), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _grantRealRole(uint256 slot, address account) internal {
        // Roles.Role.bearer[account] = true: the on-chain value (eth_getStorageAt), missing from the sparse dump.
        vm.store(address(WADS), keccak256(abi.encode(account, slot)), bytes32(uint256(1)));
    }

    /// The attack exactly as in test/AdsharesBridge_exp.sol: three wraps from the compromised minter.
    function _attack() internal {
        vm.startPrank(BRIDGE_MINTER, BRIDGE_MINTER);
        require(WADS.wrapTo(RECIPIENT, FIRST_FAKE_MINT, FAKE_NATIVE_FROM, FAKE_TXID_1), "first fake mint failed");
        require(WADS.wrapTo(RECIPIENT, SECOND_FAKE_MINT, FAKE_NATIVE_FROM, FAKE_TXID_2), "second fake mint failed");
        require(WADS.wrapTo(RECIPIENT, THIRD_FAKE_MINT, FAKE_NATIVE_FROM, FAKE_TXID_3), "third fake mint failed");
        vm.stopPrank();
    }

    /// Control: on the original code one minter key mints 1,199,999.81 unbacked wADS.
    function test_vulnerable_fakeWrapsMintUnbackedWads() public {
        uint256 balBefore = WADS.balanceOf(RECIPIENT);
        uint256 supplyBefore = WADS.totalSupply();
        uint256 allowanceBefore = WADS.minterAllowance(BRIDGE_MINTER);
        _attack();
        emit log_named_decimal_uint("vulnerable: beneficiary wADS gained", WADS.balanceOf(RECIPIENT) - balBefore, 11);
        emit log_named_decimal_uint("vulnerable: totalSupply growth", WADS.totalSupply() - supplyBefore, 11);
        assertEq(WADS.balanceOf(RECIPIENT) - balBefore, TOTAL_FAKE_MINT);
        assertEq(WADS.totalSupply() - supplyBefore, TOTAL_FAKE_MINT);
        assertEq(allowanceBefore - WADS.minterAllowance(BRIDGE_MINTER), TOTAL_FAKE_MINT);
    }

    /// Same attack on the patched code: every call is only a first-minter submission, nothing mints.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 balBefore = WADS.balanceOf(RECIPIENT);
        uint256 supplyBefore = WADS.totalSupply();
        uint256 allowanceBefore = WADS.minterAllowance(BRIDGE_MINTER);
        _attack();
        emit log_named_decimal_uint("patched: beneficiary wADS", WADS.balanceOf(RECIPIENT), 11);
        emit log_named_decimal_uint("patched: totalSupply", WADS.totalSupply(), 11);
        emit log_named_decimal_uint("patched: minter allowance", WADS.minterAllowance(BRIDGE_MINTER), 11);
        assertEq(WADS.balanceOf(RECIPIENT), balBefore, "no wADS minted to the beneficiary");
        assertEq(WADS.totalSupply(), supplyBefore, "no unbacked supply");
        assertEq(WADS.minterAllowance(BRIDGE_MINTER), allowanceBefore, "allowance untouched");

        // Re-submitting the same fake wrap from the same key does not count as a second minter.
        vm.prank(BRIDGE_MINTER, BRIDGE_MINTER);
        vm.expectRevert(bytes("WrappedADS: wrap needs a second minter"));
        WADS.wrapTo(RECIPIENT, FIRST_FAKE_MINT, FAKE_NATIVE_FROM, FAKE_TXID_1);

        // And the key cannot appoint its own second confirmer: addMinter is owner-only now.
        address sock = makeAddr("sock");
        vm.prank(BRIDGE_MINTER, BRIDGE_MINTER);
        vm.expectRevert(bytes("OwnerRole: caller does not have the Owner role"));
        WADS.addMinter(sock);
        assertFalse(WADS.isMinter(sock));
    }

    /// Honest flow: two different minters relay the same deposit -> it mints once, at the right amount.
    function test_patched_twoMintersStillWrap() public {
        _applyPatch();
        _grantRealRole(MINTERS_SLOT, SECOND_MINTER);
        assertTrue(WADS.isMinter(SECOND_MINTER));

        address user = makeAddr("user");
        uint64 txid = 0x00030000b9000001;
        uint256 amount = 1_000 * 1e11; // 1,000 ADS
        uint256 supplyBefore = WADS.totalSupply();
        uint256 allowanceBefore = WADS.minterAllowance(BRIDGE_MINTER);

        vm.prank(SECOND_MINTER);
        assertTrue(WADS.wrapTo(user, amount, FAKE_NATIVE_FROM, txid));
        assertEq(WADS.balanceOf(user), 0, "one submission does not mint");

        vm.prank(BRIDGE_MINTER);
        assertTrue(WADS.wrapTo(user, amount, FAKE_NATIVE_FROM, txid));
        assertEq(WADS.balanceOf(user), amount, "second minter's matching submission mints");
        assertEq(WADS.totalSupply(), supplyBefore + amount);
        assertEq(allowanceBefore - WADS.minterAllowance(BRIDGE_MINTER), amount, "executing minter's allowance charged");

        // The native txid can never mint again, from any minter.
        vm.prank(SECOND_MINTER);
        vm.expectRevert(bytes("WrappedADS: native tx already wrapped"));
        WADS.wrapTo(user, amount, FAKE_NATIVE_FROM, txid);

        // Unwrapping still works.
        vm.prank(user);
        (bool ok,) = address(WADS).call(
            abi.encodeWithSignature("unwrap(uint256,uint64)", amount, FAKE_NATIVE_FROM)
        );
        assertTrue(ok, "unwrap works");
        assertEq(WADS.balanceOf(user), 0);
    }

    /// The owner can still appoint minters.
    function test_patched_ownerAddsMinter() public {
        _applyPatch();
        _grantRealRole(OWNERS_SLOT, OWNER);
        address relayer = makeAddr("relayer");
        vm.prank(OWNER);
        WADS.addMinter(relayer);
        assertTrue(WADS.isMinter(relayer));
    }
}
