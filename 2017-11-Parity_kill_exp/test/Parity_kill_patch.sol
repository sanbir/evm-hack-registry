// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Parity WalletLibrary "kill" (November 2017).
//
// The fix (patch/fix.diff): `kill(address)` and its `suicide(_to)` are removed from
// WalletLibrary, as in the library code Parity proposed to restore in EIP-999 (verified at
// 0x21C9E434c669c4d73f55215A6F2130A185E127AC). The patched runtime in
// patch/runtime/<address>.hex is patch/src/WalletLibrary.sol compiled with the on-chain
// library's exact settings by crypto-training's scripts/build-poc-patch.mjs; it is the same
// code the EVM Playground runs in "Patched" mode, etched over the shared library.
//
// How the harm is measured:
// - The fork runs under the Cancun rules, where EIP-6780 keeps the code of a pre-existing
//   contract on SELFDESTRUCT. setUp switches to "shanghai" (pre-EIP-6780, the 2017 rule) so
//   SELFDESTRUCT deletes the library's code as it did on mainnet.
// - Code is deleted at the end of the transaction. On mainnet the wallets broke in LATER
//   transactions, so the attack runs in setUp and the tests (separate transactions) check
//   the library's code and use a wallet afterwards.
// - The fork state only holds the slots the original PoC touched, so a stand-in wallet
//   (WalletProxy: a delegatecall forwarder like the real Parity Wallet's fallback) is
//   created, initialized and funded before the attack.
//
// Run: _shared/run_poc.sh 2017-11-Parity_kill_exp -vv

interface IEvmVersionCheat {
    function setEvmVersion(string calldata evm) external;
}

interface IParityWalletLibrary {
    function isOwner(address _addr) external view returns (bool);
    function kill(address _to) external;
    function initWallet(address[] memory _owners, uint256 _required, uint256 _daylimit) external;
    function execute(address _to, uint256 _value, bytes calldata _data) external returns (bytes32);
}

address constant WALLET_LIBRARY = 0x863DF6BFa4469f3ead0bE8f9F2AAE51c91A907b4;

/// Stand-in for a Parity multisig Wallet: no logic of its own, every call is delegatecalled
/// into the shared WalletLibrary (the real Wallet's fallback does the same). It bubbles up the
/// library's result so a failure is visible to the caller.
contract WalletProxy {
    fallback() external payable {
        address lib = WALLET_LIBRARY;
        assembly {
            calldatacopy(0, 0, calldatasize())
            let ok := delegatecall(gas(), lib, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch ok
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }
}

abstract contract ParityKillAttackSetup is Test {
    address internal constant ATTACKER = 0xae7168Deb525862f4FEe37d987A971b385b96952; // devops199
    uint256 internal constant FORK_BLOCK = 4_501_735;
    uint256 internal constant WALLET_FUNDS = 100 ether;
    string internal constant PATCHED_RUNTIME = "patch/runtime/0x863df6bfa4469f3ead0be8f9f2aae51c91a907b4.hex";

    IParityWalletLibrary internal constant LIB = IParityWalletLibrary(WALLET_LIBRARY);
    address internal walletOwner;
    address internal payee;
    address internal wallet;
    uint256 internal libraryCodeBefore;

    function _patched() internal pure virtual returns (bool);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        IEvmVersionCheat(address(vm)).setEvmVersion("shanghai"); // 2017 SELFDESTRUCT semantics
        if (_patched()) vm.etch(WALLET_LIBRARY, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
        libraryCodeBefore = WALLET_LIBRARY.code.length;

        walletOwner = makeAddr("walletOwner");
        payee = makeAddr("payee");
        vm.label(ATTACKER, "devops199");
        vm.label(WALLET_LIBRARY, "WalletLibrary");

        // An honest user's wallet: one owner, daily limit 10 ETH, holding 100 ETH.
        wallet = address(new WalletProxy());
        vm.label(wallet, "user wallet");
        vm.prank(walletOwner);
        IParityWalletLibrary(wallet).initWallet(new address[](0), 1, 10 ether);
        vm.deal(wallet, WALLET_FUNDS);

        // The attack from test/Parity_kill_exp.sol, sent by devops199 straight to the library.
        address[] memory owners = new address[](1);
        owners[0] = ATTACKER;
        vm.startPrank(ATTACKER);
        LIB.initWallet(owners, 0, 0);
        LIB.kill(ATTACKER);
        vm.stopPrank();
    }

    /// The wallet owner tries to pay 1 ETH out of the wallet (under the daily limit).
    function _ownerPays(uint256 amount) internal returns (bool ok) {
        vm.prank(walletOwner);
        (ok,) = wallet.call(abi.encodeWithSelector(IParityWalletLibrary.execute.selector, payee, amount, ""));
    }
}

/// Control: on the original library the same two calls delete its code, and the wallet's ETH is stuck.
contract ParityKillVulnerableTest is ParityKillAttackSetup {
    function _patched() internal pure override returns (bool) {
        return false;
    }

    function test_vulnerable_libraryDestroyedWalletFrozen() public {
        emit log_named_uint("vulnerable: library code before (bytes)", libraryCodeBefore);
        emit log_named_uint("vulnerable: library code after (bytes)", WALLET_LIBRARY.code.length);
        assertGt(libraryCodeBefore, 0);
        assertEq(WALLET_LIBRARY.code.length, 0, "kill deleted the shared library's code");

        // The delegatecall into an empty address "succeeds" and does nothing.
        bool ok = _ownerPays(1 ether);
        emit log_named_decimal_uint("vulnerable: payee received (ETH)", payee.balance, 18);
        emit log_named_decimal_uint("vulnerable: wallet balance (ETH)", wallet.balance, 18);
        assertTrue(ok, "call to the codeless library does not fail");
        assertEq(payee.balance, 0, "nothing was paid");
        assertEq(wallet.balance, WALLET_FUNDS, "the wallet's ETH can no longer move");
    }
}

/// Patched: the same two calls leave the library's code in place; wallets keep working.
contract ParityKillPatchedTest is ParityKillAttackSetup {
    function _patched() internal pure override returns (bool) {
        return true;
    }

    function test_patched_exploitBlocked() public {
        emit log_named_uint("patched: library code before (bytes)", libraryCodeBefore);
        emit log_named_uint("patched: library code after (bytes)", WALLET_LIBRARY.code.length);
        // The takeover of the library's own storage still happens; it no longer leads anywhere.
        emit log_named_string("patched: attacker owns library storage", LIB.isOwner(ATTACKER) ? "true" : "false");
        assertEq(WALLET_LIBRARY.code.length, libraryCodeBefore, "library code intact");
        assertEq(keccak256(WALLET_LIBRARY.code), keccak256(vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)))));

        bool ok = _ownerPays(1 ether);
        emit log_named_decimal_uint("patched: payee received (ETH)", payee.balance, 18);
        emit log_named_decimal_uint("patched: wallet balance (ETH)", wallet.balance, 18);
        assertTrue(ok);
        assertEq(payee.balance, 1 ether, "the wallet still pays out");
        assertEq(wallet.balance, WALLET_FUNDS - 1 ether);
        assertFalse(IParityWalletLibrary(wallet).isOwner(ATTACKER), "the attacker owns nothing in the wallet");
    }

    /// The attacker, owner of the library's own storage, sends kill again in a later transaction:
    /// it lands in the fallback and does nothing.
    function test_patched_killIsNoOp() public {
        vm.deal(WALLET_LIBRARY, 1 ether);
        vm.prank(ATTACKER);
        (bool ok,) = WALLET_LIBRARY.call(abi.encodeWithSelector(IParityWalletLibrary.kill.selector, ATTACKER));
        assertTrue(ok, "the fallback accepts the call");
        assertEq(WALLET_LIBRARY.balance, 1 ether, "no suicide: the balance stays");
        assertEq(WALLET_LIBRARY.code.length, libraryCodeBefore, "code stays");
    }

    /// A new wallet can still be initialized through the patched library, exactly once,
    /// and its owner can spend under the daily limit; a non-owner cannot.
    function test_patched_newWalletInitializesAndSpends() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        IParityWalletLibrary fresh = IParityWalletLibrary(address(new WalletProxy()));
        address[] memory owners = new address[](1);
        owners[0] = bob;
        vm.prank(alice);
        fresh.initWallet(owners, 2, 1 ether);
        assertTrue(fresh.isOwner(alice) && fresh.isOwner(bob));
        vm.deal(address(fresh), 5 ether);

        address[] memory takeover = new address[](1);
        takeover[0] = ATTACKER;
        vm.prank(ATTACKER);
        vm.expectRevert();
        fresh.initWallet(takeover, 0, 0);
        assertFalse(fresh.isOwner(ATTACKER), "second init rejected");

        vm.prank(alice);
        fresh.execute(payee, 0.5 ether, "");
        assertEq(payee.balance, 0.5 ether, "owner payment under the limit goes through");

        vm.prank(ATTACKER);
        fresh.execute(ATTACKER, 1 ether, "");
        assertEq(address(fresh).balance, 4.5 ether, "non-owner sent nothing");
    }
}
