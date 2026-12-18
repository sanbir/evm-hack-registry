// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {WaleCoinAttack, IRewardsChain, ATTACKER, WALE_COIN, REWARDS_CHAIN_IMPL, WBNB_TOKEN} from "./WaleCoin_exp.sol";

// Patch verification for the WAL-E Coin (June 2025) re-initialization drain.
//
// The fix (patch/fix.diff): RewardsChain.initialize() starts with
// `require(_totalSupply == 0, "ALREADY_INITIALIZED")`. initialize() is the only code that
// writes _totalSupply, so the check passes exactly once per proxy: on the live proxy it
// already holds the minted supply and every later call reverts.
//
// patch/runtime/<impl>.hex is the patched verified source compiled with the on-chain
// settings (solc 0.8.0, optimizer 200 runs) by patch/build-runtime.py, which first checks
// that the unpatched verified source reproduces the deployed implementation. The tests
// etch it over the RewardsChain implementation the proxy delegatecalls.
//
// Offline-state note: anvil_state.json stores accounts that the historical attack CREATEd
// with code "0x00" (one STOP byte) instead of empty code, so CREATE to those addresses
// hits CreateCollision (the pre-existing failure of test/WaleCoin_exp.sol). Two
// workarounds, neither touching the victim: the attack contract is deployed with CREATE2
// and a fixed salt, and setUp() restores the empty code of 0x213f...09FC9, the address the
// proxy's re-run initialize() deploys its new DividendDistributor to. The Playground bundle
// already has that account with empty code.
//
// Run offline (from the registry root): _shared/run_poc.sh 2025-06-WaleCoin_exp -vv

/// Plain delegating proxy, for a fresh deployment of the (patched) implementation.
contract FreshProxy {
    address private immutable impl;

    constructor(address _impl) {
        impl = _impl;
    }

    fallback() external payable {
        address target = impl;
        assembly {
            calldatacopy(0, 0, calldatasize())
            let ok := delegatecall(gas(), target, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch ok
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }
}

/// Stand-in DEX factory/router for the fresh deployment (the offline fork state has no
/// PancakeSwap). It only answers the calls initialize() makes.
contract StubRouter {
    function factory() external view returns (address) {
        return address(this);
    }

    function createPair(address, address) external pure returns (address) {
        return address(0xBEEF);
    }

    function WETH() external pure returns (address) {
        return WBNB_TOKEN;
    }
}

interface IRewardsChainFull is IRewardsChain {
    function totalSupply() external view returns (uint256);
    function isAuthorized(address adr) external view returns (bool);
    function autoLiquidityReceiver() external view returns (address);
    function marketingFeeReceiver() external view returns (address);
    function setFeeReceivers(address autoLiquidityReceiver, address marketingFeeReceiver) external;
    function authorize(address adr) external;
}

contract WaleCoinPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x904d8c8ac825b70ce893cfdb133899d21e10e8b7.hex";
    IRewardsChainFull constant WAL = IRewardsChainFull(WALE_COIN);
    address constant DISTRIBUTOR_CREATE_ADDR = 0x213f2152dD4a53b78e08bB97CF45cf4bff609FC9;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 51_488_106);
        vm.deal(ATTACKER, 0); // as the PoC's balanceLog does: profit is measured from zero
        vm.etch(DISTRIBUTOR_CREATE_ADDR, ""); // empty at the fork block (see the note above)
        vm.label(ATTACKER, "Attacker");
        vm.label(WALE_COIN, "WAL-E Coin Proxy");
        vm.label(REWARDS_CHAIN_IMPL, "RewardsChain Implementation");
    }

    function _applyPatch() internal {
        vm.etch(REWARDS_CHAIN_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's own WaleCoinAttack (test/WaleCoin_exp.sol), paying out to the attacker EOA.
    function _deployAttack() internal returns (WaleCoinAttack) {
        return new WaleCoinAttack{salt: keccak256("WaleCoin_patch")}(payable(ATTACKER));
    }

    /// Control: on the original code the same attack re-initializes the proxy and drains it.
    function test_vulnerable_reinitializeDrainsBnb() public {
        uint256 bnbBefore = WALE_COIN.balance;
        WaleCoinAttack attack = _deployAttack();
        attack.execute();

        emit log_named_decimal_uint("vulnerable: proxy BNB before", bnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: attacker profit", ATTACKER.balance, 18);
        assertGt(bnbBefore, 1 ether);
        assertEq(ATTACKER.balance, bnbBefore, "attacker takes the whole balance");
        assertEq(WALE_COIN.balance, 0, "proxy drained");
        assertEq(WAL.getOwner(), address(attack), "owner hijacked");
        assertEq(WAL.router(), address(attack), "router hijacked");
    }

    /// The patched implementation: the same attack reverts at initialize() and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 bnbBefore = WALE_COIN.balance;
        uint256 supplyBefore = WAL.totalSupply();
        address ownerBefore = WAL.getOwner();
        address routerBefore = WAL.router();

        WaleCoinAttack attack = _deployAttack();
        vm.expectRevert(bytes("ALREADY_INITIALIZED"));
        attack.execute();

        emit log_named_decimal_uint("patched: live totalSupply (already set)", supplyBefore, 9);
        emit log_named_decimal_uint("patched: proxy BNB after", WALE_COIN.balance, 18);
        emit log_named_decimal_uint("patched: attacker profit", ATTACKER.balance, 18);
        assertEq(WALE_COIN.balance, bnbBefore, "proxy keeps its BNB");
        assertEq(ATTACKER.balance, 0, "attacker gains nothing");
        assertEq(WAL.getOwner(), ownerBefore, "owner unchanged");
        assertEq(WAL.router(), routerBefore, "router unchanged");
        assertEq(WAL.totalSupply(), supplyBefore, "no re-mint");
        assertEq(WAL.balanceOf(address(attack)), 0, "attack contract got no tokens");
        assertFalse(WAL.isAuthorized(address(attack)), "attack contract not authorized");

        // Even with initialize() closed, the attack contract cannot reach the buyback.
        vm.prank(address(attack));
        vm.expectRevert(bytes("!AUTHORIZED"));
        WAL.triggerZeusBuyback(bnbBefore, false);
    }

    /// A fresh deployment of the patched implementation still initializes once, then locks.
    function test_patched_firstInitializeStillWorks() public {
        _applyPatch();
        IRewardsChainFull token = IRewardsChainFull(address(new FreshProxy(REWARDS_CHAIN_IMPL)));
        StubRouter dex = new StubRouter();
        address deployer = makeAddr("deployer");

        vm.prank(deployer);
        token.initialize(address(dex));
        assertEq(token.getOwner(), deployer, "deployer owns the token");
        assertTrue(token.isAuthorized(deployer));
        assertEq(token.router(), address(dex));
        assertEq(token.totalSupply(), 1_000_000_000_000_000 * 1e9);
        assertEq(token.balanceOf(deployer), token.totalSupply(), "full supply minted to the deployer");

        address intruder = makeAddr("intruder");
        vm.prank(intruder);
        vm.expectRevert(bytes("ALREADY_INITIALIZED"));
        token.initialize(intruder);
        assertEq(token.getOwner(), deployer);
    }

    /// On the live proxy the legitimate owner keeps its admin rights under the patched code:
    /// it can authorize an operator, who can then use an `authorized` setter.
    function test_patched_ownerAdminStillWorks() public {
        _applyPatch();
        address owner = WAL.getOwner();
        address operator = makeAddr("operator");
        address newReceiver = makeAddr("receiver");

        vm.prank(owner);
        WAL.authorize(operator);
        assertTrue(WAL.isAuthorized(operator));

        vm.prank(operator);
        WAL.setFeeReceivers(newReceiver, newReceiver);
        assertEq(WAL.autoLiquidityReceiver(), newReceiver);
        assertEq(WAL.marketingFeeReceiver(), newReceiver);
    }
}
