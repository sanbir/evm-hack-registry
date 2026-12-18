// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {EquilibriaEPendleAttacker} from "./2025-08-EquilibriaEPendle.sol";

// Patch verification for the Equilibria VaultEPendle (stk-ePendle) reward-debt drain (Aug 2025).
//
// The fix (patch/fix.diff) is the one Equilibria shipped in its upgraded implementation
// 0xcf0946eb559e4fa469cebaeef628121151520d85: VaultEPendle overrides _beforeTokenTransfer and
// reverts any share movement that is not a mint or a burn. Shares then only change hands
// through deposit/withdraw, which settle reward debt first, so a fresh account can never hold
// shares with userRewardPerTokenPaid == 0.
// The patched runtime in patch/runtime/<address>.hex is the patched source compiled with the
// on-chain implementation's exact settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// The stk-ePendle proxy delegatecalls into that implementation address.
//
// Run offline: _shared/run_poc.sh 2025-08-EquilibriaEPendle_exp --match-path test/EquilibriaEPendle_patch.sol -vv

interface IVaultEPendle {
    function deposit(uint256 amount) external returns (uint256);
    function withdrawAll() external returns (uint256);
    function getReward(address account) external;
    function earned(address account, address rewardToken) external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IERC20Min {
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
}

contract EquilibriaEPendlePatchTest is Test {
    IVaultEPendle constant VAULT = IVaultEPendle(0xd30d6fD662c0d92B49F3C3E478e125BA1D968059); // stk-ePendle proxy
    address constant IMPLEMENTATION = 0x615b0B54e585ab83ba1c94a734cd4499dEc1C956; // exploited VaultEPendle
    IERC20Min constant EPENDLE = IERC20Min(0x22Fc5A29bd3d6CCe19a06f844019fd506fCe4455);
    address constant ATTACKER = 0x4DCCc719f277eBeB8F7fdB68cD4b105E5bC325db; // the exploit forwards ETH here
    address constant NATIVE = 0xeFEfeFEfeFeFEFEFEfefeFeFefEfEfEfeFEFEFEf; // PLATFORM_TOKEN_ADDRESS: native-ETH reward
    uint256 constant SEED = 0.01 ether;
    string constant PATCHED_RUNTIME = "patch/runtime/0x615b0b54e585ab83ba1c94a734cd4499dec1c956.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 23_203_451);
        vm.label(address(VAULT), "stk-ePendle (VaultEPendle proxy)");
        vm.label(IMPLEMENTATION, "VaultEPendle implementation");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(IMPLEMENTATION, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Deploys the Playground's exploit contract (test/2025-08-EquilibriaEPendle.sol) with the
    /// attacker EOA as profit receiver, and funds the 0.01 ETH seed that execute() spends.
    function _deployExploit() internal returns (EquilibriaEPendleAttacker exploit) {
        exploit = new EquilibriaEPendleAttacker(payable(ATTACKER));
        vm.deal(ATTACKER, ATTACKER.balance + SEED);
    }

    /// Control: on the original implementation the 20 fresh receivers each claim the same
    /// 0.6644 ETH of native rewards, ~13.29 ETH in total, paid out of the vault.
    function test_vulnerable_freshReceiversDrainNativeRewards() public {
        EquilibriaEPendleAttacker exploit = _deployExploit();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 vaultBefore = address(VAULT).balance;

        vm.prank(ATTACKER);
        exploit.execute{value: SEED}();

        uint256 gain = ATTACKER.balance + SEED - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker received ETH", gain, 18);
        emit log_named_decimal_uint("vulnerable: vault ETH before", vaultBefore, 18);
        emit log_named_decimal_uint("vulnerable: vault ETH after", address(VAULT).balance, 18);
        assertGt(gain, 13 ether, "vulnerable vault should pay ~13.29 ETH");
        assertLt(address(VAULT).balance, vaultBefore - 13 ether, "vault native ETH should be drained");
    }

    /// Patched: the same attack reverts at the first share transfer; no reward is paid and
    /// the vault keeps its native ETH.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        EquilibriaEPendleAttacker exploit = _deployExploit();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 vaultBefore = address(VAULT).balance;
        uint256 supplyBefore = VAULT.totalSupply();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("VaultEPendle: transfer not allowed"));
        exploit.execute{value: SEED}();

        emit log_named_decimal_uint("patched: attacker ETH before", attackerBefore, 18);
        emit log_named_decimal_uint("patched: attacker ETH after", ATTACKER.balance, 18);
        emit log_named_decimal_uint("patched: vault ETH before", vaultBefore, 18);
        emit log_named_decimal_uint("patched: vault ETH after", address(VAULT).balance, 18);
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
        assertEq(address(VAULT).balance, vaultBefore, "vault native ETH untouched");
        assertEq(VAULT.totalSupply(), supplyBefore, "no shares left minted");
    }

    /// Patched: deposit and withdraw still work for an honest user, and a holder who was
    /// in the vault when rewards arrived still earns and claims them (paid as ETH).
    function test_patched_depositWithdrawAndRewardsStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1_000 ether;
        deal(address(EPENDLE), alice, amount);

        vm.startPrank(alice);
        EPENDLE.approve(address(VAULT), amount);
        uint256 shares = VAULT.deposit(amount);
        vm.stopPrank();
        assertGt(shares, 0, "deposit mints shares");
        assertEq(VAULT.balanceOf(alice), shares, "shares credited");
        // A fresh deposit starts with no back-dated reward.
        assertEq(VAULT.earned(alice, NATIVE), 0, "no reward for history before the deposit");

        // New native-ETH rewards arrive for current holders (as queueNewRewards would do):
        // raise the ETH reward accumulator and fund the vault with the matching ETH.
        uint256 aliceEthBefore = alice.balance;
        _bumpNativeRewardPerToken(1e15); // 0.001 ETH per share
        uint256 expected = (shares * 1e15) / 1e18;
        assertEq(VAULT.earned(alice, NATIVE), expected, "holder earns the new reward");
        vm.deal(address(VAULT), address(VAULT).balance + expected);

        vm.prank(alice);
        VAULT.getReward(alice);
        assertEq(alice.balance, aliceEthBefore + expected, "reward paid in ETH");
        emit log_named_decimal_uint("patched: alice shares", shares, 18);
        emit log_named_decimal_uint("patched: alice claimed ETH", expected, 18);

        vm.prank(alice);
        uint256 out = VAULT.withdrawAll();
        assertEq(VAULT.balanceOf(alice), 0, "shares burned");
        assertEq(EPENDLE.balanceOf(alice), out, "withdrawn ePendle received");
        assertApproxEqAbs(out, amount, 10, "deposit returned (share rounding only)");
        emit log_named_decimal_uint("patched: alice withdrew ePendle", out, 18);
    }

    /// Patched: shares cannot be moved between accounts, by transfer or transferFrom.
    function test_patched_shareTransfersRevert() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(address(EPENDLE), alice, 10 ether);

        vm.startPrank(alice);
        EPENDLE.approve(address(VAULT), 10 ether);
        uint256 shares = VAULT.deposit(10 ether);
        vm.expectRevert(bytes("VaultEPendle: transfer not allowed"));
        VAULT.transfer(bob, shares);
        VAULT.approve(bob, shares);
        vm.stopPrank();

        vm.prank(bob);
        vm.expectRevert(bytes("VaultEPendle: transfer not allowed"));
        VAULT.transferFrom(alice, bob, shares);
        assertEq(VAULT.balanceOf(alice), shares, "alice keeps her shares");
        assertEq(VAULT.balanceOf(bob), 0, "bob received nothing");
    }

    /// rewards is `mapping(address => Reward)` at a storage slot found by probing:
    /// keccak(NATIVE . slot).rewardPerTokenStored must equal the live accumulator.
    function _bumpNativeRewardPerToken(uint256 delta) internal {
        (bool ok, bytes memory ret) = address(VAULT).staticcall(abi.encodeWithSignature("rewards(address)", NATIVE));
        require(ok, "rewards getter");
        (uint256 rpt,) = abi.decode(ret, (uint256, uint256));
        for (uint256 slot = 0; slot < 400; slot++) {
            bytes32 key = keccak256(abi.encode(NATIVE, slot));
            if (uint256(vm.load(address(VAULT), key)) == rpt && rpt != 0) {
                vm.store(address(VAULT), key, bytes32(rpt + delta));
                return;
            }
        }
        revert("rewards slot not found");
    }
}
