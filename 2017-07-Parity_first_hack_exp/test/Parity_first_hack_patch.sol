// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Parity multisig "first hack" (July 2017).
//
// The fix (patch/fix.diff): a new `only_uninitialized` modifier
// (`if (m_numOwners > 0) throw;`) on initWallet / initMultiowned / initDaylimit, as in
// the WalletLibrary Parity redeployed on July 20, 2017. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/WalletLibrary.sol)
// compiled with the on-chain library's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode. It is etched over the shared library that every Wallet proxy
// delegatecalls.
//
// Run offline: _shared/run_poc.sh 2017-07-Parity_first_hack_exp --match-path test/Parity_first_hack_patch.sol -vv

interface IParityWalletPatchTest {
    function initWallet(address[] memory _owners, uint256 _required, uint256 _daylimit) external;
    function execute(address _to, uint256 _value, bytes calldata _data) external;
    function isOwner(address _addr) external view returns (bool);
    function getOwner(uint256 ownerIndex) external view returns (address);
    function m_required() external view returns (uint256);
    function m_numOwners() external view returns (uint256);
    function m_dailyLimit() external view returns (uint256);
}

address constant WALLET_LIBRARY = 0xa657491C1e7F16AdB39B9b60E87BbB8d93988bc3;

/// A bare delegatecall proxy with no storage of its own, standing in for a freshly
/// deployed (not yet initialized) Parity Wallet. Unlike the real Wallet fallback it
/// bubbles up the library's result, so a failed init is visible to the caller.
contract FreshWalletProxy {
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

contract ParityFirstHackPatchTest is Test {
    address internal constant ATTACKER = 0xB3764761E297D6f121e79C32A65829Cd1dDb4D32;
    IParityWalletPatchTest internal constant VICTIM_WALLET =
        IParityWalletPatchTest(0xBEc591De75b8699A3Ba52F073428822d0Bfc0D7e);
    uint256 internal constant FORK_BLOCK = 4_043_799;
    uint256 internal constant STOLEN_AMOUNT = 82_189_932_605_820_062_911_880;
    string constant PATCHED_RUNTIME = "patch/runtime/0xa657491c1e7f16adb39b9b60e87bbb8d93988bc3.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(ATTACKER, "attacker");
        vm.label(address(VICTIM_WALLET), "Parity victim wallet");
        vm.label(WALLET_LIBRARY, "WalletLibrary");
    }

    function _applyPatch() internal {
        vm.etch(WALLET_LIBRARY, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The attack from test/Parity_first_hack_exp.sol: re-initialize, then drain.
    /// `expectInitRevert`: on the patched library the re-initialization reverts (the
    /// modifier throws; the deployed proxy turns the failed delegatecall into an invalid
    /// opcode, so there is no revert data). The drain call is still sent.
    function _attack(bool expectInitRevert) internal returns (uint256 attackerGain) {
        address[] memory owners = new address[](1);
        owners[0] = ATTACKER;
        uint256 attackerBefore = ATTACKER.balance;
        vm.startPrank(ATTACKER);
        if (expectInitRevert) vm.expectRevert();
        VICTIM_WALLET.initWallet(owners, 0, STOLEN_AMOUNT);
        VICTIM_WALLET.execute(ATTACKER, STOLEN_AMOUNT, "");
        vm.stopPrank();
        attackerGain = ATTACKER.balance - attackerBefore;
    }

    /// Control: the unpatched library lets anyone re-initialize the live wallet and drain it.
    function test_vulnerable_walletDrained() public {
        assertEq(address(VICTIM_WALLET).balance, STOLEN_AMOUNT);
        uint256 gain = _attack(false);
        emit log_named_decimal_uint("vulnerable: attacker gain (ETH)", gain, 18);
        emit log_named_uint("vulnerable: m_required after", VICTIM_WALLET.m_required());
        emit log_named_uint("vulnerable: m_numOwners after", VICTIM_WALLET.m_numOwners());
        assertEq(address(VICTIM_WALLET).balance, 0, "wallet drained");
        assertEq(gain, STOLEN_AMOUNT, "attacker took the whole balance");
        assertTrue(VICTIM_WALLET.isOwner(ATTACKER), "attacker became an owner");
    }

    /// Patched: the same two calls leave the wallet's owners, threshold, limit and ETH untouched.
    function test_patched_exploitBlocked() public {
        uint256 requiredBefore = VICTIM_WALLET.m_required();
        uint256 numOwnersBefore = VICTIM_WALLET.m_numOwners();
        uint256 limitBefore = VICTIM_WALLET.m_dailyLimit();
        address[] memory ownersBefore = new address[](numOwnersBefore);
        for (uint256 i = 0; i < numOwnersBefore; i++) ownersBefore[i] = VICTIM_WALLET.getOwner(i);

        _applyPatch();
        uint256 gain = _attack(true);

        emit log_named_decimal_uint("patched: attacker gain (ETH)", gain, 18);
        emit log_named_decimal_uint("patched: wallet balance (ETH)", address(VICTIM_WALLET).balance, 18);
        emit log_named_uint("patched: m_required", VICTIM_WALLET.m_required());
        emit log_named_uint("patched: m_numOwners", VICTIM_WALLET.m_numOwners());
        emit log_named_decimal_uint("patched: m_dailyLimit (ETH)", VICTIM_WALLET.m_dailyLimit(), 18);

        assertEq(gain, 0, "attacker gains nothing");
        assertEq(address(VICTIM_WALLET).balance, STOLEN_AMOUNT, "wallet keeps its ETH");
        assertFalse(VICTIM_WALLET.isOwner(ATTACKER), "attacker is not an owner");
        assertEq(VICTIM_WALLET.m_required(), requiredBefore, "threshold unchanged");
        assertEq(VICTIM_WALLET.m_numOwners(), numOwnersBefore, "owner count unchanged");
        assertEq(VICTIM_WALLET.m_dailyLimit(), limitBefore, "daily limit unchanged");
        for (uint256 i = 0; i < numOwnersBefore; i++) {
            assertEq(VICTIM_WALLET.getOwner(i), ownersBefore[i], "owner table unchanged");
        }
    }

    /// Patched: a new, empty wallet can still be initialized, exactly once.
    function test_patched_freshWalletInitializesOnce() public {
        _applyPatch();
        IParityWalletPatchTest fresh = IParityWalletPatchTest(address(new FreshWalletProxy()));
        address deployer = makeAddr("deployer");
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address[] memory owners = new address[](2);
        owners[0] = alice;
        owners[1] = bob;

        vm.prank(deployer);
        fresh.initWallet(owners, 2, 1 ether);
        // slots 0/1/2 = m_required / m_numOwners / m_dailyLimit
        assertEq(uint256(vm.load(address(fresh), bytes32(uint256(0)))), 2, "m_required set");
        assertEq(uint256(vm.load(address(fresh), bytes32(uint256(1)))), 3, "deployer + 2 owners");
        assertEq(uint256(vm.load(address(fresh), bytes32(uint256(2)))), 1 ether, "daily limit set");
        assertTrue(fresh.isOwner(alice) && fresh.isOwner(bob) && fresh.isOwner(deployer));

        address[] memory takeover = new address[](1);
        takeover[0] = ATTACKER;
        vm.prank(ATTACKER);
        vm.expectRevert();
        fresh.initWallet(takeover, 0, type(uint256).max);
        assertFalse(fresh.isOwner(ATTACKER), "second init rejected");
        assertEq(uint256(vm.load(address(fresh), bytes32(uint256(0)))), 2, "m_required unchanged");
    }

    /// Patched: an owner of the fresh wallet can still make a single-signature payment
    /// under the daily limit (the fork state holds only the victim-wallet slots the original
    /// PoC touched, so its real owners' m_ownerIndex entries are not available here).
    function test_patched_ownerCanStillSpendUnderLimit() public {
        _applyPatch();
        IParityWalletPatchTest fresh = IParityWalletPatchTest(address(new FreshWalletProxy()));
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address payee = makeAddr("payee");
        address[] memory owners = new address[](1);
        owners[0] = bob;
        vm.prank(alice);
        fresh.initWallet(owners, 2, 1 ether);
        vm.deal(address(fresh), 10 ether);

        vm.prank(alice);
        fresh.execute(payee, 0.5 ether, "");
        assertEq(payee.balance, 0.5 ether, "payment sent");
        assertEq(address(fresh).balance, 9.5 ether);
        assertEq(uint256(vm.load(address(fresh), bytes32(uint256(3)))), 0.5 ether, "m_spentToday");

        // A non-owner still cannot spend: onlyowner skips the body.
        vm.prank(ATTACKER);
        fresh.execute(ATTACKER, 1 ether, "");
        assertEq(address(fresh).balance, 9.5 ether, "non-owner sent nothing");
    }
}
