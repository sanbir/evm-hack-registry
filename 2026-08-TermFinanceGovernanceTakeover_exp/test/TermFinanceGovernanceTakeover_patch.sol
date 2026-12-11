// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";

// Patch verification for the Term Finance governance takeover (Aug 2026).
//
// The fix (patch/fix.diff): Zodiac Delay's setTxCooldown() only accepts a cooldown that is
// at least the current one, so the captured DAO can no longer zero the 7-day cooldown and
// execute its queued vault calls in the same transaction. The patched runtime in
// patch/runtime/<address>.hex is the patched Delay mastercopy compiled with the on-chain
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the
// same code the EVM Playground runs in "Patched" mode. The Term Delay at 0x35C99CF4… is a
// minimal proxy that delegatecalls this mastercopy, so etching the mastercopy patches it.
//
// Run offline: _shared/run_poc.sh 2026-08-TermFinanceGovernanceTakeover_exp --match-path test/TermFinanceGovernanceTakeover_patch.sol -vv

interface IExecuteProposal {
    function executeProposal() external;
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

interface IDelay {
    function owner() external view returns (address);
    function txCooldown() external view returns (uint256);
    function txExpiration() external view returns (uint256);
    function txNonce() external view returns (uint256);
    function queueNonce() external view returns (uint256);
    function setTxCooldown(uint256 cooldown) external;
    function enableModule(address module) external;
    function execTransactionFromModule(address to, uint256 value, bytes calldata data, uint8 operation)
        external
        returns (bool);
    function executeNextTx(address to, uint256 value, bytes calldata data, uint8 operation) external;
}

interface IYearnVault {
    function totalAssets() external view returns (uint256);
    function totalIdle() external view returns (uint256);
    function update_debt(address strategy, uint256 target_debt, uint256 max_loss) external returns (uint256);
}

interface IYearnVaultStrategies {
    function strategies(address) external view returns (uint256, uint256, uint256, uint256);
}

address constant ATTACKER = 0xa908b3472d76e7744baB0A5911768a4a6300612B;
address constant GOVERNOR = 0x64E477800051EFb06Ae4086f4b258b270668b4dF;
address constant DELAY = 0x35C99CF4a5DF2D9bCd822BeE32676D9590229e33; // Term's Delay (minimal proxy)
address constant DELAY_MASTERCOPY = 0xd54895B1121A2eE3f37b502F507631FA1331BED6; // vulnerable code, etched
address constant ETH_META_VAULT = 0x26fCb50eEC367ddAB060ccf5E7394Cecd95F7Db2;
address constant AAVE_STRATEGY = 0x330732581D30076137a1159B3aE8780158D902bE; // first strategy the attack unwinds
address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

uint256 constant FORK_BLOCK = 25_816_048;
uint256 constant COOLDOWN = 608_400; // txCooldown at the fork block (~7 days)

contract TermFinanceGovernanceTakeoverPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xd54895b1121a2ee3f37b502f507631fa1331bed6.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(ATTACKER, "Attacker");
        vm.label(GOVERNOR, "GovernorProxy");
        vm.label(DELAY, "ZodiacDelay");
        vm.label(DELAY_MASTERCOPY, "DelayMastercopy");
        vm.label(ETH_META_VAULT, "ETH Meta Vault");
        vm.label(WETH, "WETH");
    }

    function _applyPatch() internal {
        vm.etch(DELAY_MASTERCOPY, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal {
        vm.prank(ATTACKER, ATTACKER);
        IExecuteProposal(GOVERNOR).executeProposal();
    }

    /// Control: on the original Delay the proposal zeros the cooldown and drains the vault.
    function test_vulnerable_proposalDrainsVault() public {
        assertEq(IDelay(DELAY).txCooldown(), COOLDOWN);
        _attack();
        uint256 profit = IERC20Min(WETH).balanceOf(ATTACKER);
        (,, uint256 aaveDebt,) = IYearnVaultStrategies(ETH_META_VAULT).strategies(AAVE_STRATEGY);
        emit log_named_decimal_uint("vulnerable: attacker WETH", profit, 18);
        emit log_named_decimal_uint("vulnerable: Aave strategy debt after", aaveDebt, 18);
        emit log_named_uint("vulnerable: Delay txCooldown after", IDelay(DELAY).txCooldown());
        assertEq(IDelay(DELAY).txCooldown(), 0, "cooldown zeroed");
        assertEq(aaveDebt, 0, "strategy unwound");
        assertGe(profit, 2_841_743_517_563_533_112_109, "vault drained");
    }

    /// The patched Delay: the same proposal reverts and nothing leaves the vault.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 vaultBefore = IYearnVault(ETH_META_VAULT).totalAssets();
        uint256 idleBefore = IYearnVault(ETH_META_VAULT).totalIdle();
        uint256 queueBefore = IDelay(DELAY).queueNonce();
        (,, uint256 debtBefore,) = IYearnVaultStrategies(ETH_META_VAULT).strategies(AAVE_STRATEGY);

        // Action 4 of the proposal (Delay.executeNextTx) fails with "Transaction is still in
        // cooldown"; the Aragon DAO wraps it as ActionFailed(4) and the whole proposal reverts.
        vm.expectRevert(abi.encodeWithSignature("ActionFailed(uint256)", 4));
        _attack();

        emit log_named_decimal_uint("patched: attacker WETH", IERC20Min(WETH).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: vault totalAssets", IYearnVault(ETH_META_VAULT).totalAssets(), 18);
        emit log_named_uint("patched: Delay txCooldown", IDelay(DELAY).txCooldown());
        assertEq(IERC20Min(WETH).balanceOf(ATTACKER), 0, "attacker gets no WETH");
        assertEq(IYearnVault(ETH_META_VAULT).totalAssets(), vaultBefore, "vault assets unchanged");
        assertEq(IYearnVault(ETH_META_VAULT).totalIdle(), idleBefore, "no strategy unwound");
        (,, uint256 debtAfter,) = IYearnVaultStrategies(ETH_META_VAULT).strategies(AAVE_STRATEGY);
        assertEq(debtAfter, debtBefore, "Aave strategy keeps its debt");
        assertEq(IDelay(DELAY).txCooldown(), COOLDOWN, "cooldown still 7 days");
        assertEq(IDelay(DELAY).queueNonce(), queueBefore, "nothing left in the queue");
    }

    /// The fix itself: the owner can raise the cooldown but can no longer lower it.
    function test_patched_cooldownCanOnlyBeRaised() public {
        _applyPatch();
        address owner = IDelay(DELAY).owner();

        vm.prank(owner);
        vm.expectRevert(bytes("Cooldown can only be increased"));
        IDelay(DELAY).setTxCooldown(0);

        vm.prank(owner);
        vm.expectRevert(bytes("Cooldown can only be increased"));
        IDelay(DELAY).setTxCooldown(COOLDOWN - 1);

        vm.prank(owner);
        IDelay(DELAY).setTxCooldown(COOLDOWN); // unchanged value is fine
        vm.prank(owner);
        IDelay(DELAY).setTxCooldown(COOLDOWN + 1 days);
        assertEq(IDelay(DELAY).txCooldown(), COOLDOWN + 1 days, "cooldown raised");
    }

    /// The Delay still does its job: a queued vault call executes once the 7-day cooldown has passed.
    function test_patched_queuedTxExecutesAfterCooldown() public {
        _applyPatch();
        address module = makeAddr("honestModule");
        vm.prank(IDelay(DELAY).owner());
        IDelay(DELAY).enableModule(module);

        (,, uint256 debtBefore,) = IYearnVaultStrategies(ETH_META_VAULT).strategies(AAVE_STRATEGY);
        uint256 idleBefore = IYearnVault(ETH_META_VAULT).totalIdle();
        assertGt(debtBefore, 0, "strategy has debt");
        bytes memory data = abi.encodeCall(IYearnVault.update_debt, (AAVE_STRATEGY, 0, 10_000));

        vm.prank(module);
        IDelay(DELAY).execTransactionFromModule(ETH_META_VAULT, 0, data, 0);

        vm.expectRevert(bytes("Transaction is still in cooldown"));
        IDelay(DELAY).executeNextTx(ETH_META_VAULT, 0, data, 0);

        vm.warp(block.timestamp + COOLDOWN);
        IDelay(DELAY).executeNextTx(ETH_META_VAULT, 0, data, 0);

        (,, uint256 debtAfter,) = IYearnVaultStrategies(ETH_META_VAULT).strategies(AAVE_STRATEGY);
        emit log_named_decimal_uint("patched: strategy debt before", debtBefore, 18);
        emit log_named_decimal_uint("patched: strategy debt after", debtAfter, 18);
        assertEq(debtAfter, 0, "debt update executed after the cooldown");
        assertGt(IYearnVault(ETH_META_VAULT).totalIdle(), idleBefore, "WETH back in the vault");
    }
}
