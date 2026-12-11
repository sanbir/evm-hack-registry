// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Harmony Horizon bridge (Jun 2022) multisig key compromise.
//
// The fix (patch/fix.diff): MultiSigWallet.isConfirmed() keeps the stored `required`
// check and adds a floor in code: the number of confirmations must also reach 4/5 of
// owners.length, the 4-of-5 threshold Harmony moved the bridge multisig to after the hack.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/MultiSigWallet.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2022-06-Harmony_multisig_exp -vv

interface IMultiSig {
    function required() external view returns (uint256);
    function getOwners() external view returns (address[] memory);
    function isOwner(address) external view returns (bool);
    function transactionCount() external view returns (uint256);
    function submitTransaction(address destination, uint256 value, bytes calldata data)
        external
        returns (uint256 transactionId);
    function confirmTransaction(uint256 transactionId) external;
    function isConfirmed(uint256 transactionId) external view returns (bool);
    function getConfirmationCount(uint256 transactionId) external view returns (uint256);
    function transactions(uint256)
        external
        view
        returns (address destination, uint256 value, bytes memory data, bool executed);
}

interface IEthManager {
    function wallet() external view returns (address);
    function usedEvents_(bytes32) external view returns (bool);
    function unlockToken(address ethTokenAddr, uint256 amount, address recipient, bytes32 receiptId) external;
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

contract HarmonyMultisigPatchTest is Test {
    IMultiSig constant MULTISIG = IMultiSig(0x715CdDa5e9Ad30A0cEd14940F9997EE611496De6);
    IEthManager constant MANAGER = IEthManager(0x2dCCDB493827E15a5dC8f8b72147E6c4A5620857);
    IERC20Min constant USDT = IERC20Min(0xdAC17F958D2ee523a2206206994597C13D831ec7);

    address constant OWNER_1 = 0xf845A7ee8477AD1FB4446651E548901a2635A915; // compromised, submits
    address constant OWNER_2 = 0x812d8622C6F3c45959439e7ede3C580dA06f8f25; // compromised, confirms
    address constant ATTACKER = 0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496; // recipient in test/Harmony_multisig_exp.sol

    uint256 constant AMOUNT = 9_981_000_000_000; // 9,981,000 USDT (6 decimals)
    bytes32 constant RECEIPT_ID = 0xd48d952695ede26c0ac11a6028ab1be6059e9d104b55208931a84e99ef5479b6;
    uint256 constant ISOWNER_SLOT = 2; // mapping(address => bool) public isOwner

    string constant PATCHED_RUNTIME = "patch/runtime/0x715cdda5e9ad30a0ced14940f9997ee611496de6.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 15_012_645);
        vm.label(address(MULTISIG), "MultiSigWallet");
        vm.label(address(MANAGER), "ERC20EthManager");
        vm.label(address(USDT), "USDT");
    }

    function _applyPatch() internal {
        vm.etch(address(MULTISIG), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The attack from test/Harmony_multisig_exp.sol: the same payload, submitted by owner #1
    /// and confirmed by owner #2.
    function _attack() internal returns (uint256 txId) {
        bytes memory payload =
            abi.encodeWithSelector(IEthManager.unlockToken.selector, address(USDT), AMOUNT, ATTACKER, RECEIPT_ID);
        assertEq(bytes4(payload), bytes4(0xfe7f61ea), "unlockToken selector");
        vm.prank(OWNER_1);
        txId = MULTISIG.submitTransaction(address(MANAGER), 0, payload);
        vm.prank(OWNER_2);
        MULTISIG.confirmTransaction(txId);
    }

    /// Control: on the original code two owner keys release 9,981,000 USDT.
    function test_vulnerable_twoKeysDrainUsdt() public {
        assertEq(MULTISIG.required(), 2, "stored threshold");
        assertEq(MULTISIG.getOwners().length, 4, "owners at the fork block");

        uint256 managerBefore = USDT.balanceOf(address(MANAGER));
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);
        uint256 txId = _attack();

        (,,, bool executed) = MULTISIG.transactions(txId);
        emit log_named_decimal_uint("vulnerable: attacker USDT gained", USDT.balanceOf(ATTACKER) - attackerBefore, 6);
        emit log_named_decimal_uint(
            "vulnerable: manager USDT lost", managerBefore - USDT.balanceOf(address(MANAGER)), 6
        );
        assertTrue(executed, "the unlock executed");
        assertEq(USDT.balanceOf(ATTACKER) - attackerBefore, AMOUNT, "attacker receives 9,981,000 USDT");
        assertEq(managerBefore - USDT.balanceOf(address(MANAGER)), AMOUNT, "bridge loses 9,981,000 USDT");
    }

    /// The patched multisig: the same two calls succeed, but the transaction is not executed,
    /// and the bridge keeps its USDT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 managerBefore = USDT.balanceOf(address(MANAGER));
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);

        uint256 txId = _attack();

        (,,, bool executed) = MULTISIG.transactions(txId);
        emit log_named_uint("patched: confirmations", MULTISIG.getConfirmationCount(txId));
        emit log_named_decimal_uint("patched: manager USDT", USDT.balanceOf(address(MANAGER)), 6);
        emit log_named_decimal_uint("patched: attacker USDT", USDT.balanceOf(ATTACKER), 6);
        assertEq(MULTISIG.getConfirmationCount(txId), 2, "both stolen keys confirmed");
        assertFalse(MULTISIG.isConfirmed(txId), "2 confirmations are not a quorum");
        assertFalse(executed, "the unlock was not executed");
        assertFalse(MANAGER.usedEvents_(RECEIPT_ID), "receiptId not consumed");
        assertEq(USDT.balanceOf(ATTACKER), attackerBefore, "attacker gains no USDT");
        assertEq(USDT.balanceOf(address(MANAGER)), managerBefore, "bridge keeps its USDT");
    }

    /// Honest flow: a legitimate unlock confirmed by every owner (4 of the 4 owners at the fork
    /// block, the 4/5 floor rounded up) executes and pays the user; 3 confirmations do not.
    function test_patched_unlockExecutesWithFourOfFourOwners() public {
        _applyPatch();
        address[] memory owners = MULTISIG.getOwners();
        assertEq(owners.length, 4);
        // The fork snapshot (anvil_state.json) only holds the storage the attack touched, so
        // isOwner of the two owners the attack never used reads 0 offline. They are in `owners`,
        // which the constructor / addOwner only fill together with isOwner = true: restore it.
        for (uint256 i = 0; i < owners.length; i++) {
            vm.store(address(MULTISIG), keccak256(abi.encode(owners[i], ISOWNER_SLOT)), bytes32(uint256(1)));
            assertTrue(MULTISIG.isOwner(owners[i]));
        }

        address alice = makeAddr("alice");
        uint256 amount = 1_000_000_000; // 1,000 USDT
        bytes32 receiptId = keccak256("harmony-burn-receipt");
        bytes memory payload =
            abi.encodeWithSelector(IEthManager.unlockToken.selector, address(USDT), amount, alice, receiptId);

        vm.prank(owners[0]);
        uint256 txId = MULTISIG.submitTransaction(address(MANAGER), 0, payload);
        for (uint256 i = 1; i < 3; i++) {
            vm.prank(owners[i]);
            MULTISIG.confirmTransaction(txId);
        }
        (,,, bool executed) = MULTISIG.transactions(txId);
        assertEq(MULTISIG.getConfirmationCount(txId), 3);
        assertFalse(executed, "3 of 4 owners is below the floor");
        assertEq(USDT.balanceOf(alice), 0);

        vm.prank(owners[3]);
        MULTISIG.confirmTransaction(txId);
        (,,, executed) = MULTISIG.transactions(txId);
        assertTrue(executed, "4 of 4 owners executes");
        assertTrue(MANAGER.usedEvents_(receiptId), "receiptId consumed");
        assertEq(USDT.balanceOf(alice), amount, "alice receives her 1,000 USDT");
        emit log_named_decimal_uint("patched: alice USDT after 4 confirmations", USDT.balanceOf(alice), 6);
    }
}
