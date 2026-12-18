// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {
    SubQuerySettingsExploit,
    SQContracts,
    ATTACKER,
    SETTINGS_PROXY,
    STAKING_PROXY,
    SQT
} from "./SubQuerySettings_exp.sol";

// Patch verification for the SubQuery Settings registry hijack (Base, Apr 2026).
//
// The fix (patch/fix.diff) is SubQuery's own commit 2bb43d5 ("Fix owneronly for settings"):
// Settings.setContractAddress() and Settings.setBatchAddress() get the onlyOwner modifier the
// contract already inherits from OwnableUpgradeable. The patched runtime in
// patch/runtime/<address>.hex is the patched Settings source compiled with the on-chain
// contract's exact settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is
// the same code the EVM Playground runs in "Patched" mode. The Settings proxy delegatecalls into
// that implementation address.
//
// Run offline: _shared/run_poc.sh 2026-04-SubQuerySettings_exp --match-path test/SubQuerySettings_patch.sol -vv

interface ISettingsFull {
    function owner() external view returns (address);
    function getContractAddress(SQContracts sq) external view returns (address);
    function setContractAddress(SQContracts sq, address _address) external;
    function setBatchAddress(SQContracts[] calldata _sq, address[] calldata _address) external;
}

interface IERC20Bal {
    function balanceOf(address) external view returns (uint256);
}

contract SubQuerySettingsPatchTest is Test {
    ISettingsFull constant SETTINGS = ISettingsFull(SETTINGS_PROXY);
    IERC20Bal constant SQT_TOKEN = IERC20Bal(SQT);
    address constant SETTINGS_IMPL = 0xf282737992Da4217bf5f8B6AE621181e84d7d3b9; // the vulnerable implementation
    string constant PATCHED_RUNTIME = "patch/runtime/0xf282737992da4217bf5f8b6ae621181e84d7d3b9.hex";

    // OwnableUpgradeable._owner of the Settings proxy (slot 0x33). The vulnerable run never reads it,
    // so anvil_state.json does not contain it; this is its real value at block 44,590,468
    // (`cast storage 0x1d1e8C85A2C99575fCb95903C9aD9Ae2aDEA54fc 0x33 --block 44590468` on Base).
    // The Playground overlay sets the same value through patch.json `storageOverrides`.
    bytes32 constant OWNER_SLOT = bytes32(uint256(0x33));
    address constant SETTINGS_OWNER = 0xDD93Add934dCc40b54f3d701C5666CFf1C9FD0Df;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 44_590_468);
        vm.store(SETTINGS_PROXY, OWNER_SLOT, bytes32(uint256(uint160(SETTINGS_OWNER))));
        vm.label(SETTINGS_PROXY, "SubQuery Settings proxy");
        vm.label(SETTINGS_IMPL, "Settings implementation");
        vm.label(STAKING_PROXY, "SubQuery Staking proxy");
        vm.label(SETTINGS_OWNER, "Settings owner");
    }

    function _applyPatch() internal {
        vm.etch(SETTINGS_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// anvil_state.json already holds code at this test contract's first CREATE address (the PoC's
    /// helper was recorded there), so plain `new` hits CreateCollision; CREATE2 with a fixed salt
    /// deploys the same exploit contract at a free address.
    function _deployExploit() internal returns (SubQuerySettingsExploit) {
        return new SubQuerySettingsExploit{salt: bytes32("subquery-patch")}(ATTACKER);
    }

    /// Control: on the original implementation the helper rebinds both roles and drains Staking.
    function test_vulnerable_exploitDrainsStaking() public {
        uint256 stakingBefore = SQT_TOKEN.balanceOf(STAKING_PROXY);
        uint256 attackerBefore = SQT_TOKEN.balanceOf(ATTACKER);

        SubQuerySettingsExploit exploit = _deployExploit();
        vm.prank(ATTACKER);
        exploit.attack();

        uint256 profit = SQT_TOKEN.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: Staking SQT before", stakingBefore, 18);
        emit log_named_decimal_uint("vulnerable: Staking SQT after", SQT_TOKEN.balanceOf(STAKING_PROXY), 18);
        emit log_named_decimal_uint("vulnerable: attacker profit SQT", profit, 18);
        assertEq(SQT_TOKEN.balanceOf(STAKING_PROXY), 0, "vulnerable Staking should be drained");
        assertGt(profit, 218_000_000 ether, "attacker should take ~218.07M SQT");
    }

    /// Patched: the same attack reverts at setBatchAddress(); no role changes, no SQT moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        address managerBefore = SETTINGS.getContractAddress(SQContracts.StakingManager);
        address distributorBefore = SETTINGS.getContractAddress(SQContracts.RewardsDistributor);
        uint256 stakingBefore = SQT_TOKEN.balanceOf(STAKING_PROXY);
        uint256 attackerBefore = SQT_TOKEN.balanceOf(ATTACKER);

        SubQuerySettingsExploit exploit = _deployExploit();
        vm.prank(ATTACKER);
        vm.expectRevert("Ownable: caller is not the owner");
        exploit.attack();

        emit log_named_address("patched: Settings owner", SETTINGS.owner());
        emit log_named_decimal_uint("patched: Staking SQT after", SQT_TOKEN.balanceOf(STAKING_PROXY), 18);
        emit log_named_decimal_uint("patched: attacker SQT after", SQT_TOKEN.balanceOf(ATTACKER), 18);
        assertEq(SETTINGS.getContractAddress(SQContracts.StakingManager), managerBefore, "StakingManager unchanged");
        assertEq(
            SETTINGS.getContractAddress(SQContracts.RewardsDistributor), distributorBefore, "RewardsDistributor unchanged"
        );
        assertEq(SQT_TOKEN.balanceOf(STAKING_PROXY), stakingBefore, "Staking keeps all its SQT");
        assertGt(stakingBefore, 218_000_000 ether);
        assertEq(SQT_TOKEN.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
    }

    /// The patch keeps the registry usable: the owner can still rewire roles with both setters,
    /// while any other caller is rejected by setContractAddress() too.
    function test_patched_ownerCanStillUpdateRegistry() public {
        _applyPatch();
        assertEq(SETTINGS.owner(), SETTINGS_OWNER);
        address newManager = makeAddr("newStakingManager");
        address newDistributor = makeAddr("newRewardsDistributor");
        address newTreasury = makeAddr("newTreasury");

        SQContracts[] memory ids = new SQContracts[](2);
        ids[0] = SQContracts.StakingManager;
        ids[1] = SQContracts.RewardsDistributor;
        address[] memory addrs = new address[](2);
        addrs[0] = newManager;
        addrs[1] = newDistributor;

        vm.prank(SETTINGS_OWNER);
        SETTINGS.setBatchAddress(ids, addrs);
        assertEq(SETTINGS.getContractAddress(SQContracts.StakingManager), newManager, "owner batch-set manager");
        assertEq(SETTINGS.getContractAddress(SQContracts.RewardsDistributor), newDistributor, "owner batch-set distributor");

        vm.prank(SETTINGS_OWNER);
        SETTINGS.setContractAddress(SQContracts.Treasury, newTreasury);
        assertEq(SETTINGS.getContractAddress(SQContracts.Treasury), newTreasury, "owner set treasury");

        // The single-entry setter is guarded as well (SubQuery's report names it as the exploited entry point).
        vm.prank(ATTACKER);
        vm.expectRevert("Ownable: caller is not the owner");
        SETTINGS.setContractAddress(SQContracts.StakingManager, ATTACKER);
        assertEq(SETTINGS.getContractAddress(SQContracts.StakingManager), newManager, "non-owner write rejected");

        // Length check still applies for the owner.
        vm.prank(SETTINGS_OWNER);
        vm.expectRevert("ST001");
        SETTINGS.setBatchAddress(ids, new address[](1));
    }
}
