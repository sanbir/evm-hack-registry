// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {ReddioExploit} from "./Reddio_exp.sol";

// Patch verification for the Reddio RedSonic Vault (Sep 2026) double-count.
//
// The fix (patch/fix.diff): the vault's LidoProvider (delegatecalled by the diamond) keeps a
// ledger of the stETH shares it staked itself (`investedShares`, appended to its diamond
// storage struct). getAssetBalance() values the ETH class's Lido leg from that ledger instead
// of from the vault's raw stETH balance, so stETH that arrives any other way (a stETH-class
// deposit, a donation) no longer moves the rsvETH price. The patched runtime in
// patch/runtime/<address>.hex is built by crypto-training's scripts/build-poc-patch.mjs from
// patch/src/... with the on-chain compiler settings; it is the code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-09-Reddio_exp --match-path test/Reddio_patch.sol -vv

interface IVault {
    function depositEth() external payable;
    function manualWithdraw(address vToken, uint256 amount) external;
    function ethVTokenAddress() external view returns (address);
    function getTotalAssetBalance(address asset) external view returns (uint256);
    function getRemainingBalance(address asset) external view returns (uint256);
    function delegateBySelf(address provider, bytes memory callData) external returns (bytes memory);
}

interface IStETH {
    function submit(address referral) external payable returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function balanceOf(address) external view returns (uint256);
}

contract ReddioPatchTest is Test {
    address constant ATTACKER = 0x70f2333d21Ed7E7D105F6578227A9A747687982C;
    IVault constant VAULT = IVault(0x4315990D9eeAFFdFAfD49958b4851F203FA1126f);
    address constant LIDO_PROVIDER = 0x23310B0523843c290bBaDAF0B8bBD321c3E39c62;
    IStETH constant STETH = IStETH(0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84);
    address constant NATIVE_ETH = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    string constant PATCHED_RUNTIME = "patch/runtime/0x23310b0523843c290bbadaf0b8bbd321c3e39c62.hex";

    ReddioExploit exploit;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25912200);
        exploit = new ReddioExploit(ATTACKER);
        vm.label(address(VAULT), "RedSonicVault");
        vm.label(LIDO_PROVIDER, "LidoProvider");
        vm.label(address(STETH), "stETH");
    }

    function _applyPatch() internal {
        vm.etch(LIDO_PROVIDER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the attack drains the ETH class.
    /// forge-config: default.evm_version = "cancun"
    function test_vulnerable_exploitDrainsEthClass() public {
        uint256 vaultEthBefore = address(VAULT).balance;
        uint256 eoaBefore = ATTACKER.balance;

        vm.prank(ATTACKER, ATTACKER);
        exploit.attack();

        uint256 gain = ATTACKER.balance - eoaBefore;
        emit log_named_decimal_uint("vulnerable: attacker gain (ETH)", gain, 18);
        emit log_named_decimal_uint("vulnerable: vault ETH lost", vaultEthBefore - address(VAULT).balance, 18);
        assertGt(gain, 9 ether, "vulnerable vault should be drained");
    }

    /// Same attack, same block, against the patched LidoProvider: the stETH-class deposit no
    /// longer lifts the rsvETH price, the attacker cannot repay the flash loan, and the whole
    /// transaction reverts. The vault keeps every wei.
    /// forge-config: default.evm_version = "cancun"
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 vaultEthBefore = address(VAULT).balance;
        uint256 vaultStEthBefore = STETH.balanceOf(address(VAULT));
        uint256 ethClassBefore = VAULT.getTotalAssetBalance(NATIVE_ETH);
        uint256 eoaBefore = ATTACKER.balance;

        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert();
        exploit.attack();

        emit log_named_decimal_uint("patched: vault ETH", address(VAULT).balance, 18);
        emit log_named_decimal_uint("patched: ETH-class total", VAULT.getTotalAssetBalance(NATIVE_ETH), 18);
        assertEq(ATTACKER.balance, eoaBefore, "attacker gained ETH");
        assertEq(address(VAULT).balance, vaultEthBefore, "vault lost ETH");
        assertEq(STETH.balanceOf(address(VAULT)), vaultStEthBefore, "vault stETH changed");
        assertEq(VAULT.getTotalAssetBalance(NATIVE_ETH), ethClassBefore, "ETH-class total changed");
    }

    /// The root cause directly: stETH that reaches the vault without going through the Lido
    /// provider (here a plain transfer) must not move the ETH class's NAV on the patched code.
    /// forge-config: default.evm_version = "cancun"
    function test_patched_foreignStEthNotCountedForEthClass() public {
        uint256 snap = vm.snapshotState();

        // Control on the original code: a stETH transfer inflates the ETH-class total.
        uint256 before = VAULT.getTotalAssetBalance(NATIVE_ETH);
        _sendStEthToVault(10 ether);
        uint256 inflated = VAULT.getTotalAssetBalance(NATIVE_ETH);
        emit log_named_decimal_uint("original: ETH-class total grew by", inflated - before, 18);
        assertGt(inflated, before + 9.9 ether, "original code should count foreign stETH");

        // Same transfer on the patched code: the ETH-class total does not move.
        vm.revertToState(snap);
        _applyPatch();
        uint256 patchedBefore = VAULT.getTotalAssetBalance(NATIVE_ETH);
        _sendStEthToVault(10 ether);
        uint256 patchedAfter = VAULT.getTotalAssetBalance(NATIVE_ETH);
        emit log_named_decimal_uint("patched: ETH-class total before", patchedBefore, 18);
        emit log_named_decimal_uint("patched: ETH-class total after", patchedAfter, 18);
        assertEq(patchedAfter, patchedBefore, "patched: foreign stETH must not count");
    }

    /// Functionality: the provider's invest() still stakes the ETH class's idle ETH with Lido,
    /// the patched ledger records the shares, and getAssetBalance() reports the stake: the Lido
    /// leg grows by the invested amount and the ETH-class total stays put.
    /// (The diamond's operator entry point is not in the offline fork state, so the test drives
    /// the provider exactly as InvestmentManagerFacet.invest() does: a delegatecall from the vault,
    /// via the vault's own delegateBySelf().)
    /// forge-config: default.evm_version = "cancun"
    function test_patched_investIsCountedForEthClass() public {
        _applyPatch();
        uint256 amount = 5 ether;
        uint256 totalBefore = VAULT.getTotalAssetBalance(NATIVE_ETH);
        uint256 legBefore = totalBefore - VAULT.getRemainingBalance(NATIVE_ETH);

        vm.prank(address(VAULT));
        VAULT.delegateBySelf(LIDO_PROVIDER, abi.encodeWithSignature("invest(address,uint256)", NATIVE_ETH, amount));

        uint256 totalAfter = VAULT.getTotalAssetBalance(NATIVE_ETH);
        uint256 legAfter = totalAfter - VAULT.getRemainingBalance(NATIVE_ETH);
        emit log_named_decimal_uint("patched: Lido leg before", legBefore, 18);
        emit log_named_decimal_uint("patched: Lido leg after", legAfter, 18);
        emit log_named_decimal_uint("patched: ETH-class total before", totalBefore, 18);
        emit log_named_decimal_uint("patched: ETH-class total after", totalAfter, 18);
        assertApproxEqAbs(legAfter - legBefore, amount, 2, "Lido leg should grow by the staked ETH");
        assertApproxEqAbs(totalAfter, totalBefore, 2, "investing must not change the ETH-class total");
    }

    /// Functionality: an honest rsvETH depositor gets their ETH back on the patched code.
    /// forge-config: default.evm_version = "cancun"
    function test_patched_honestDepositAndWithdraw() public {
        _applyPatch();
        address user = makeAddr("user");
        vm.deal(user, 10 ether);
        IERC20 rsvEth = IERC20(VAULT.ethVTokenAddress());

        vm.startPrank(user);
        VAULT.depositEth{value: 10 ether}();
        uint256 shares = rsvEth.balanceOf(user);
        VAULT.manualWithdraw(address(rsvEth), shares);
        vm.stopPrank();

        emit log_named_uint("patched: rsvETH minted", shares);
        emit log_named_decimal_uint("patched: user ETH back", user.balance, 18);
        assertGt(shares, 0, "no shares minted");
        assertApproxEqAbs(user.balance, 10 ether, 10, "honest user should get its ETH back");
    }

    function _sendStEthToVault(uint256 amount) internal {
        address donor = makeAddr("donor");
        vm.deal(donor, amount + 1 ether);
        vm.startPrank(donor);
        STETH.submit{value: amount}(address(0));
        STETH.transfer(address(VAULT), STETH.balanceOf(donor));
        vm.stopPrank();
    }

}
