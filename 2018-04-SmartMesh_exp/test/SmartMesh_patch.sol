// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";

// Patch verification for the SmartMesh (SMT) proxyOverflow mint (April 2018, CVE-2018-10376).
//
// The fix (patch/fix.diff): transferProxy's balance guard first rejects a wrapping sum,
//     if(_feeSmt + _value < _value || balances[_from] < _feeSmt + _value) revert();
// so `_value + _feeSmt` can no longer wrap to 0 and bypass the check. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/SMT.sol) compiled with the
// on-chain contract's exact compiler settings (solc 0.4.18, optimizer off); it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run: _shared/run_poc.sh 2018-04-SmartMesh_exp -vv

interface ISMT {
    function transferProxy(
        address _from,
        address _to,
        uint256 _value,
        uint256 _feeSmt,
        uint8 _v,
        bytes32 _r,
        bytes32 _s
    ) external returns (bool);
    function balanceOf(address _owner) external view returns (uint256);
    function getNonce(address _addr) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

contract SmartMeshPatchTest is Test {
    ISMT internal constant SMT = ISMT(0x55F93985431Fc9304077687a35A1BA103dC1e081);
    address internal constant ATTACKER = 0xd6a09BDB29e1EafA92a30373c44b09E2e2e0651E;
    address internal constant FROM_TO = 0xDF31A499A5A8358b74564f1e2214B31bB34Eb46F; // ecrecover output
    uint256 internal constant VALUE = 0x8fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff;
    uint256 internal constant FEE_SMT = 0x7000000000000000000000000000000000000000000000000000000000000001;
    uint8 internal constant V = 27;
    bytes32 internal constant R = 0x87790587c256045860b8fe624e5807a658424fad18c2348460e40ecf10fc8799;
    bytes32 internal constant S = 0x6c879b1e8a0a62f23b47aa57a3369d416dd783966bd1dda0394c04163a98d8d8;
    uint256 internal constant BALANCES_SLOT = 5; // StandardToken.balances
    string constant PATCHED_RUNTIME = "patch/runtime/0x55f93985431fc9304077687a35a1ba103dc1e081.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 5_499_034);
        vm.label(address(SMT), "SMT");
        vm.label(ATTACKER, "attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(SMT), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The attack from test/SmartMesh_exp.sol, sent by the attacker EOA (the relayer).
    function _attack() internal {
        vm.prank(ATTACKER);
        SMT.transferProxy(FROM_TO, FROM_TO, VALUE, FEE_SMT, V, R, S);
    }

    function _setBalance(address who, uint256 amount) internal {
        vm.store(address(SMT), keccak256(abi.encode(who, BALANCES_SLOT)), bytes32(amount));
        assertEq(SMT.balanceOf(who), amount, "balances slot");
    }

    /// A holder's signed transferProxy authorization, hashed as SMT does (no prefix).
    function _sign(uint256 pk, address to, uint256 value, uint256 fee)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        address from = vm.addr(pk);
        bytes32 h = keccak256(abi.encodePacked(from, to, value, fee, SMT.getNonce(from)));
        (v, r, s) = vm.sign(pk, h);
    }

    /// Control: the original SMT mints ~5.07e58 SMT to the relayer and ~6.51e58 to _to from nothing.
    function test_vulnerable_mintsFromNothing() public {
        assertEq(SMT.balanceOf(ATTACKER), 0);
        uint256 toBefore = SMT.balanceOf(FROM_TO);
        _attack();
        emit log_named_decimal_uint("vulnerable: attacker SMT", SMT.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: _to SMT", SMT.balanceOf(FROM_TO), 18);
        assertEq(SMT.balanceOf(ATTACKER), FEE_SMT, "relayer minted _feeSmt");
        assertEq(SMT.balanceOf(FROM_TO), toBefore + VALUE, "_to minted _value");
        assertEq(SMT.getNonce(FROM_TO), 1, "nonce bumped");
    }

    /// Patched: the same call reverts; no balance or nonce changes.
    function test_patched_exploitBlocked() public {
        uint256 toBefore = SMT.balanceOf(FROM_TO);
        uint256 nonceBefore = SMT.getNonce(FROM_TO);
        _applyPatch();

        vm.expectRevert(bytes(""));
        _attack();

        emit log_named_decimal_uint("patched: attacker SMT", SMT.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: _to SMT", SMT.balanceOf(FROM_TO), 18);
        assertEq(SMT.balanceOf(ATTACKER), 0, "nothing minted to the relayer");
        assertEq(SMT.balanceOf(FROM_TO), toBefore, "nothing minted to _to");
        assertEq(SMT.getNonce(FROM_TO), nonceBefore, "nonce unchanged");
    }

    /// Patched: an honest signed relay still works and debits value + fee from the signer.
    function test_patched_relayedTransferStillWorks() public {
        _applyPatch();
        uint256 alicePk = 0xA11CE;
        address alice = vm.addr(alicePk);
        address bob = makeAddr("bob");
        address relayer = makeAddr("relayer");
        _setBalance(alice, 1000 ether);

        (uint8 v, bytes32 r, bytes32 s) = _sign(alicePk, bob, 100 ether, 2 ether);
        vm.prank(relayer);
        assertTrue(SMT.transferProxy(alice, bob, 100 ether, 2 ether, v, r, s));

        emit log_named_decimal_uint("patched relay: alice SMT", SMT.balanceOf(alice), 18);
        assertEq(SMT.balanceOf(alice), 898 ether, "alice pays value + fee");
        assertEq(SMT.balanceOf(bob), 100 ether, "bob receives value");
        assertEq(SMT.balanceOf(relayer), 2 ether, "relayer receives fee");
        assertEq(SMT.getNonce(alice), 1, "nonce bumped");

        // The same signature cannot be replayed (nonce is part of the hash).
        vm.prank(relayer);
        vm.expectRevert(bytes(""));
        SMT.transferProxy(alice, bob, 100 ether, 2 ether, v, r, s);
    }

    /// Patched: a signer cannot relay more than it holds, and a signed wrapping pair is rejected too.
    function test_patched_overspendAndSignedOverflowRevert() public {
        _applyPatch();
        uint256 alicePk = 0xA11CE;
        address alice = vm.addr(alicePk);
        address relayer = makeAddr("relayer");
        _setBalance(alice, 10 ether);

        (uint8 v, bytes32 r, bytes32 s) = _sign(alicePk, alice, 9 ether, 2 ether);
        vm.prank(relayer);
        vm.expectRevert(bytes(""));
        SMT.transferProxy(alice, alice, 9 ether, 2 ether, v, r, s);

        // Even with a genuine signature, value + fee == 2^256 no longer passes the guard.
        (v, r, s) = _sign(alicePk, alice, VALUE, FEE_SMT);
        vm.prank(relayer);
        vm.expectRevert(bytes(""));
        SMT.transferProxy(alice, alice, VALUE, FEE_SMT, v, r, s);

        assertEq(SMT.balanceOf(alice), 10 ether, "alice unchanged");
        assertEq(SMT.balanceOf(relayer), 0, "relayer got nothing");
    }
}
