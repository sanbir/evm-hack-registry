// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {
    RWAVaultAttack,
    ATTACKER,
    RWA_VAULT_ENTRY,
    USDC_TOKEN,
    BLOCK_MINER
} from "./RWAVault_exp.sol";

// Patch verification for the RWAVault (Apr 2026) ERC4626 withdraw allowance bypass.
//
// The fix (patch/fix.diff): the overridden withdraw() and redeem() run the guard of
// OpenZeppelin's ERC4626._withdraw that the overrides dropped:
//     if (_msgSender() != owner) _spendAllowance(owner, _msgSender(), shares);
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode. The vault entry 0xb9c7… is a clone that delegatecalls
// the implementation 0x317a…, so the implementation is etched.
//
// Run offline: _shared/run_poc.sh 2026-04-RWAVault_exp --match-path test/RWAVault_patch.sol -vv

interface IRWAVaultLike {
    function withdraw(uint256 assets, address receiver, address owner) external returns (uint256);
    function redeem(uint256 shares, address receiver, address owner) external returns (uint256);
    function maxWithdraw(address owner) external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
}

interface IUSDC {
    function balanceOf(address account) external view returns (uint256);
}

contract RWAVaultPatchTest is Test {
    uint256 constant FORK_BLOCK = 24_979_315;
    uint256 constant ATTACK_TIMESTAMP = 1_777_388_411;
    address constant VAULT_IMPL = 0x317aA10528Ff675eF4C358ea6a5B7B5494325733;
    string constant PATCHED_RUNTIME = "patch/runtime/0x317aa10528ff675ef4c358ea6a5b7b5494325733.hex";

    // The largest depositor drained by the attack (270,000 USDC requested).
    address constant VICTIM = 0x5070Faba9361046c30b3f1976A13C1CaD09e8483;
    // The first depositor the attack targets.
    address constant FIRST_VICTIM = 0xC15D1F621480DD6b298A1AFF41E63b67E32ED51b;

    // The fork snapshot already has code at this test contract's first CREATE address (the PoC's own
    // `new RWAVaultAttack` collides there), so the attack contract is deployed with CREATE2.
    bytes32 constant ATTACK_SALT = keccak256("RWAVault patch test");

    IRWAVaultLike constant vault = IRWAVaultLike(RWA_VAULT_ENTRY);
    IUSDC constant usdc = IUSDC(USDC_TOKEN);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.warp(ATTACK_TIMESTAMP);
        vm.coinbase(BLOCK_MINER);
        vm.label(RWA_VAULT_ENTRY, "RWAVault entry clone");
        vm.label(VAULT_IMPL, "RWAVault implementation");
    }

    function _applyPatch() internal {
        vm.etch(VAULT_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal returns (RWAVaultAttack exploit) {
        exploit = new RWAVaultAttack{salt: ATTACK_SALT}(ATTACKER);
        vm.prank(ATTACKER);
        exploit.execute();
    }

    /// Control: the unpatched vault is drained by the PoC's own attack contract.
    function test_vulnerable_depositorsDrained() public {
        uint256 vaultBefore = usdc.balanceOf(RWA_VAULT_ENTRY);
        uint256 attackerBefore = usdc.balanceOf(ATTACKER);
        _attack();
        uint256 profit = usdc.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: vault USDC before", vaultBefore, 6);
        emit log_named_decimal_uint("vulnerable: vault USDC after", usdc.balanceOf(RWA_VAULT_ENTRY), 6);
        emit log_named_decimal_uint("vulnerable: attacker USDC profit", profit, 6);
        assertGt(profit, 387_000_000_000, "vulnerable vault should be drained");
        assertEq(vault.balanceOf(VICTIM), 0, "victim's shares burned without approval");
    }

    /// The patched vault: the same attack reverts on its first unapproved withdraw.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 vaultBefore = usdc.balanceOf(RWA_VAULT_ENTRY);
        uint256 attackerBefore = usdc.balanceOf(ATTACKER);
        uint256 victimShares = vault.balanceOf(VICTIM);
        uint256 firstVictimShares = vault.balanceOf(FIRST_VICTIM);

        RWAVaultAttack exploit = new RWAVaultAttack{salt: ATTACK_SALT}(ATTACKER);
        assertEq(vault.allowance(FIRST_VICTIM, address(exploit)), 0, "no depositor approved the attacker");
        vm.prank(ATTACKER);
        // ERC20InsufficientAllowance(spender, allowance, needed): selector only, the shares needed vary.
        vm.expectPartialRevert(bytes4(keccak256("ERC20InsufficientAllowance(address,uint256,uint256)")));
        exploit.execute();

        emit log_named_decimal_uint("patched: vault USDC before", vaultBefore, 6);
        emit log_named_decimal_uint("patched: vault USDC after", usdc.balanceOf(RWA_VAULT_ENTRY), 6);
        emit log_named_decimal_uint("patched: attacker USDC profit", usdc.balanceOf(ATTACKER) - attackerBefore, 6);
        assertEq(usdc.balanceOf(RWA_VAULT_ENTRY), vaultBefore, "vault keeps every depositor's USDC");
        assertEq(usdc.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(usdc.balanceOf(address(exploit)), 0, "attack contract gets nothing");
        assertEq(vault.balanceOf(VICTIM), victimShares, "victim keeps its shares");
        assertEq(vault.balanceOf(FIRST_VICTIM), firstVictimShares, "first victim keeps its shares");
    }

    /// redeem() had the same omission and is fixed the same way.
    function test_patched_unapprovedRedeemBlocked() public {
        _applyPatch();
        uint256 shares = vault.balanceOf(VICTIM);
        address thief = makeAddr("thief");
        vm.prank(thief);
        vm.expectRevert(
            abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", thief, 0, shares)
        );
        vault.redeem(shares, thief, VICTIM);
        assertEq(vault.balanceOf(VICTIM), shares, "shares untouched");
    }

    /// Honest flow: a depositor withdraws its own position, no approval needed.
    function test_patched_ownerWithdrawsOwnPosition() public {
        _applyPatch();
        uint256 net = vault.maxWithdraw(VICTIM);
        assertGt(net, 0);
        uint256 victimUsdcBefore = usdc.balanceOf(VICTIM);
        uint256 vaultBefore = usdc.balanceOf(RWA_VAULT_ENTRY);

        vm.prank(VICTIM);
        vault.withdraw(type(uint256).max, VICTIM, VICTIM);

        uint256 received = usdc.balanceOf(VICTIM) - victimUsdcBefore;
        emit log_named_decimal_uint("owner withdraw: maxWithdraw before", net, 6);
        emit log_named_decimal_uint("owner withdraw: USDC received (principal + remaining interest)", received, 6);
        assertGe(received, net, "owner gets at least its net position");
        assertEq(vaultBefore - usdc.balanceOf(RWA_VAULT_ENTRY), received, "paid from the vault");
        assertEq(vault.balanceOf(VICTIM), 0, "all shares burned");
    }

    /// Honest flow: ERC4626 delegated withdraw still works within the owner's approval and spends it.
    function test_patched_approvedOperatorWithdraws() public {
        _applyPatch();
        address operator = makeAddr("operator");
        address receiver = makeAddr("receiver");
        uint256 shares = vault.balanceOf(VICTIM);
        uint256 approved = shares / 2;

        vm.prank(VICTIM);
        vault.approve(operator, approved);

        // A quarter of the position fits inside the approval of half the shares.
        uint256 quarter = vault.maxWithdraw(VICTIM) / 4;
        vm.prank(operator);
        uint256 burned = vault.withdraw(quarter, receiver, VICTIM);

        assertEq(usdc.balanceOf(receiver), quarter, "receiver paid the requested assets");
        assertEq(vault.balanceOf(VICTIM), shares - burned, "owner's shares burned");
        assertEq(vault.allowance(VICTIM, operator), approved - burned, "allowance spent by the shares burned");
        emit log_named_decimal_uint("operator withdraw: USDC to receiver", quarter, 6);
        emit log_named_uint("operator withdraw: shares burned", burned);
        emit log_named_uint("operator withdraw: allowance left", approved - burned);

        // Taking the rest of the position needs more shares than the remaining allowance.
        uint256 rest = vault.maxWithdraw(VICTIM);
        vm.prank(operator);
        vm.expectPartialRevert(bytes4(keccak256("ERC20InsufficientAllowance(address,uint256,uint256)")));
        vault.withdraw(rest, receiver, VICTIM);
        assertEq(usdc.balanceOf(receiver), quarter, "nothing beyond the approval");
    }
}
