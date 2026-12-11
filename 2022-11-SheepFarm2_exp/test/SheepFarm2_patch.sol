// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

// The PoC's own AttackContract (whole attack in its constructor), reused unchanged.
import "./SheepFarm2_exp.sol";

// Patch verification for SheepFarm (BSC, Nov 2022).
//
// The fix (patch/fix.diff): register() writes `villages[user].timestamp = block.timestamp`,
// the field its own `require(villages[user].timestamp == 0, "just new users")` guard reads,
// so the referral bonus can only be collected once per address. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/SheepFarm.sol) compiled with
// the on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2022-11-SheepFarm2_exp --match-path test/SheepFarm2_patch.sol -vv

interface ISheepFarmFull {
    function register(address neighbor) external;
    function addGems() external payable;
    function upgradeVillage(uint256 farmId) external;
    function collectMoney() external;
    function withdrawMoney(uint256 wool) external;
}

contract SheepFarm2PatchTest is Test {
    address constant FARM_ADDR = 0x4726010da871f4b57b5031E3EA48Bde961F122aA;
    address constant NEIGHBOR = 0x14598f3a9f3042097486DC58C65780Daf3e3acFB;
    string constant PATCHED_RUNTIME = "patch/runtime/0x4726010da871f4b57b5031e3ea48bde961f122aa.hex";
    uint256 constant SEED = 5e14; // what the PoC sends to each AttackContract
    // The fork state already holds code at this test contract's CREATE addresses (the original
    // PoC's AttackContract, which is why test/SheepFarm2_exp.sol fails with CreateCollision),
    // so the same AttackContract is deployed with CREATE2 here.
    bytes32 constant SALT = keccak256("SheepFarm2_patch");

    ISheepFarmFull constant farm = ISheepFarmFull(FARM_ADDR);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 23_089_184);
        vm.label(FARM_ADDR, "SheepFarm");
        vm.label(NEIGHBOR, "neighbor");
    }

    function _applyPatch() internal {
        vm.etch(FARM_ADDR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // `villages` is the mapping at storage slot 0; Village fields: gems +0, money +1, timestamp +4.
    // (Read from storage: the public getter returns 14 values and hits "stack too deep".)
    function _field(address user, uint256 offset) internal view returns (uint256) {
        bytes32 base = keccak256(abi.encode(user, uint256(0)));
        return uint256(vm.load(FARM_ADDR, bytes32(uint256(base) + offset)));
    }

    function _gems(address user) internal view returns (uint256) {
        return _field(user, 0);
    }

    function _money(address user) internal view returns (uint256) {
        return _field(user, 1);
    }

    function _timestamp(address user) internal view returns (uint256) {
        return _field(user, 4);
    }

    /// Control: the unpatched SheepFarm pays out 3.0556 BNB to 4 throw-away contracts.
    function test_vulnerable_exploitDrainsBank() public {
        uint256 farmBefore = FARM_ADDR.balance;
        uint256 before = address(this).balance;
        for (uint256 i; i < 4; ++i) {
            new AttackContract{value: SEED, salt: bytes32(uint256(SALT) + i)}();
        }
        uint256 profit = address(this).balance - before;
        emit log_named_decimal_uint("vulnerable: attacker profit (BNB)", profit, 18);
        emit log_named_decimal_uint("vulnerable: SheepFarm bank lost (BNB)", farmBefore - FARM_ADDR.balance, 18);
        assertEq(profit, 3.0556 ether, "vulnerable SheepFarm should pay out 3.0556 BNB");
    }

    /// The patched SheepFarm: the second register() reverts, so the attack cannot even start.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 farmBefore = FARM_ADDR.balance;
        uint256 before = address(this).balance;

        vm.expectRevert(bytes("just new users"));
        new AttackContract{value: SEED, salt: SALT}();

        emit log_named_decimal_uint("patched: SheepFarm bank before (BNB)", farmBefore, 18);
        emit log_named_decimal_uint("patched: SheepFarm bank after (BNB)", FARM_ADDR.balance, 18);
        assertEq(FARM_ADDR.balance, farmBefore, "the bank keeps every wei");
        assertEq(address(this).balance, before, "attacker gains nothing");
    }

    /// The patch keeps the game working: a new user gets the 20-gem bonus exactly once, can buy
    /// gems, build a farm and withdraw the wool it produces. The earlier registration timestamp
    /// adds no wool for the time before the first upgrade.
    function test_patched_registerOnceThenPlay() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 1 ether);

        vm.startPrank(alice);
        farm.register(NEIGHBOR);
        assertEq(_gems(alice), 20, "referral bonus once");
        assertEq(_timestamp(alice), block.timestamp, "registration recorded");

        vm.expectRevert(bytes("just new users"));
        farm.register(NEIGHBOR);
        assertEq(_gems(alice), 20, "no second bonus");

        vm.warp(block.timestamp + 10 hours);
        farm.addGems{value: 0.01 ether}(); // 20 gems
        assertEq(_gems(alice), 40);

        farm.upgradeVillage(0); // costs 400 / 10 = 40 gems, yield 5 wool/hr
        assertEq(_gems(alice), 0);

        vm.warp(block.timestamp + 2 hours);
        farm.collectMoney();
        assertEq(_money(alice), 10, "2 hours x 5 wool, nothing for the 10 hours before the upgrade");

        uint256 balBefore = alice.balance;
        farm.withdrawMoney(10);
        vm.stopPrank();
        assertEq(alice.balance - balBefore, 10 * 5e12 * 98 / 100, "wool redeemed minus the 2% fee");
    }

    receive() external payable {}
}
