// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Bancor BancorNetwork incident (June 18, 2020).
//
// The fix (patch/fix.diff): TokenHandler's safeApprove / safeTransfer / safeTransferFrom
// go from `public` to `internal`, as in Bancor's own fix commit 47d8663 (contracts
// v0.6.4). The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/BancorNetwork.sol) compiled with the on-chain contract's exact compiler
// settings (0.4.26, 200 runs); it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched"
// mode.
//
// Run offline: _shared/run_poc.sh 2020-06-Bancor_exp --match-path test/Bancor_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

/// The helper selectors BancorNetwork exposed before the fix.
interface IBancorHelpers {
    function safeApprove(address _token, address _spender, uint256 _value) external;
    function safeTransfer(address _token, address _to, uint256 _value) external;
    function safeTransferFrom(address _token, address _from, address _to, uint256 _value) external;
}

interface IBancorOwned {
    function owner() external view returns (address);
    function withdrawTokens(address _token, address _to, uint256 _amount) external;
}

contract BancorPatchTest is Test {
    address constant BANCOR_NETWORK = 0x5f58058C0eC971492166763c8C22632B583F667f;
    address constant VICTIM = 0xfd0B4DAa7bA535741E6B5Ba28Cba24F9a816E67E;
    address constant ATTACKER = 0x14Fa61Fd261aB950b9cE07685180A9555ab5d665; // incident sweep EOA
    IERC20Min constant XBP = IERC20Min(0x28dee01D53FED0Edf5f6E310BF8Ef9311513Ae40);
    uint256 constant VICTIM_BALANCE = 905_987_977_635_678_910_008_152;
    string constant PATCHED_RUNTIME = "patch/runtime/0x5f58058c0ec971492166763c8c22632b583f667f.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 10_307_563);
        vm.label(BANCOR_NETWORK, "BancorNetwork");
        vm.label(VICTIM, "victim");
        vm.label(ATTACKER, "attacker");
        vm.label(address(XBP), "XBP");
    }

    function _applyPatch() internal {
        vm.etch(BANCOR_NETWORK, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The attack from test/Bancor_exp.sol: one call, victim's full XBP balance to the attacker.
    function _attack(bool expectRevert) internal {
        uint256 amount = XBP.balanceOf(VICTIM); // read first: expectRevert applies to the next call
        vm.prank(ATTACKER);
        if (expectRevert) vm.expectRevert(bytes(""));
        IBancorHelpers(BANCOR_NETWORK).safeTransferFrom(address(XBP), VICTIM, ATTACKER, amount);
    }

    /// Control: on the original code the victim's approval to Bancor is enough to drain it.
    function test_vulnerable_drainsApprovedBalance() public {
        assertEq(XBP.balanceOf(VICTIM), VICTIM_BALANCE);
        assertEq(XBP.balanceOf(ATTACKER), 0);
        _attack(false);
        emit log_named_decimal_uint("vulnerable: victim XBP", XBP.balanceOf(VICTIM), 18);
        emit log_named_decimal_uint("vulnerable: attacker XBP", XBP.balanceOf(ATTACKER), 18);
        assertEq(XBP.balanceOf(VICTIM), 0, "victim drained");
        assertEq(XBP.balanceOf(ATTACKER), VICTIM_BALANCE, "attacker took the full balance");
    }

    /// Same call against the patched code: no function matches the selector, the call
    /// reverts with empty data, and the victim keeps every XBP and its allowance.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 allowanceBefore = XBP.allowance(VICTIM, BANCOR_NETWORK);
        _attack(true);
        emit log_named_decimal_uint("patched: victim XBP", XBP.balanceOf(VICTIM), 18);
        emit log_named_decimal_uint("patched: attacker XBP", XBP.balanceOf(ATTACKER), 18);
        assertEq(XBP.balanceOf(VICTIM), VICTIM_BALANCE, "victim keeps its XBP");
        assertEq(XBP.balanceOf(ATTACKER), 0, "attacker gets nothing");
        assertEq(XBP.allowance(VICTIM, BANCOR_NETWORK), allowanceBefore, "allowance untouched");
    }

    /// The other two helpers were public too (safeTransfer would hand out tokens the
    /// network holds, safeApprove would approve them to anyone). Both are gone as well.
    function test_patched_otherHelpersNotCallable() public {
        _applyPatch();
        deal(address(XBP), BANCOR_NETWORK, 1_000 ether);
        vm.startPrank(ATTACKER);
        vm.expectRevert(bytes(""));
        IBancorHelpers(BANCOR_NETWORK).safeTransfer(address(XBP), ATTACKER, 1_000 ether);
        vm.expectRevert(bytes(""));
        IBancorHelpers(BANCOR_NETWORK).safeApprove(address(XBP), ATTACKER, type(uint256).max);
        vm.stopPrank();
        assertEq(XBP.balanceOf(BANCOR_NETWORK), 1_000 ether, "network keeps its tokens");
        assertEq(XBP.allowance(BANCOR_NETWORK, ATTACKER), 0, "no allowance granted");
    }

    /// The helpers still work from inside the contract: the owner's withdrawTokens() reaches
    /// the now-internal safeTransfer and moves tokens the network holds.
    function test_patched_ownerWithdrawUsesInternalSafeTransfer() public {
        _applyPatch();
        address owner = makeAddr("owner");
        address recipient = makeAddr("recipient");
        // The offline fork snapshot holds no BancorNetwork storage; Owned.owner is slot 0.
        vm.store(BANCOR_NETWORK, bytes32(uint256(0)), bytes32(uint256(uint160(owner))));
        assertEq(IBancorOwned(BANCOR_NETWORK).owner(), owner);

        vm.prank(VICTIM);
        XBP.transfer(BANCOR_NETWORK, 100 ether); // tokens sent to the network by mistake

        vm.prank(ATTACKER);
        vm.expectRevert("ERR_ACCESS_DENIED");
        IBancorOwned(BANCOR_NETWORK).withdrawTokens(address(XBP), ATTACKER, 100 ether);

        vm.prank(owner);
        IBancorOwned(BANCOR_NETWORK).withdrawTokens(address(XBP), recipient, 100 ether);
        assertEq(XBP.balanceOf(recipient), 100 ether, "owner withdrawal delivered");
        assertEq(XBP.balanceOf(BANCOR_NETWORK), 0, "network balance moved out");
    }
}
