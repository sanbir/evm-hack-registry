// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {Exploit, IDAGrowToken, IDAGrowRegistry} from "./2026-12-DAGrow.sol";

// Patch verification for the DAGrow retired-registry reward theft (Ethereum, 2026-12-25).
//
// The fix (patch/fix.diff): the retired user registry (UserContract, 0x44B0…19B1) no longer
// allocates ids. registerUser() and registerInitialUser() revert with "Registry retired" instead
// of running userCounter++. The attack needs a fresh id from this registry (619, 620, …) because
// the retired claim gateway resolves the caller through it and the pre-sale ledger then pays the
// position that carries the same number, which belongs to a user of the live registry.
//
// The gateway and the ledger are proxies with unverified implementations, so they cannot be
// patched from source; this patch closes the verified half of the bug. patch/runtime/<address>.hex
// is the patched source compiled with the on-chain contract's exact settings (solc 0.8.31,
// optimizer off; the original source reproduces the deployed bytecode). crypto-training's
// scripts/build-poc-patch.mjs builds it, and it is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run-poc/run_poc.sh 2026-12-DAGrow_exp --match-path test/DAGrow_patch.sol -vv

interface IRetiredRegistry {
    struct UserData {
        uint256 userId;
        address userAddress;
        uint256 nftId;
        uint256 fuel;
        string customName;
        uint256 referredBy;
        string referralCode;
    }

    function userCounter() external view returns (uint256);
    function getUserById(uint256 userId) external view returns (UserData memory);
    function getUserByAddressAndNft(address wallet, uint256 tokenId) external view returns (UserData memory);
    function getUserByReferralCode(string calldata code) external view returns (bool);
    function isNameTaken(string calldata name) external view returns (bool);
}

interface IRetiredRegistration {
    function registrationFee() external view returns (uint256);
    function regUser(string calldata referrer, string calldata name) external;
    function updateName(string calldata newName, uint256 userId) external returns (bool);
}

interface IPreSaleLedger {
    // Returns (positions[], principal, total rewards, claimable rewards, ...). Only the leading words are read.
    function getUserPortfolio(uint256 userId)
        external
        view
        returns (uint256 positionsOffset, uint256 principal, uint256 totalRewards, uint256 claimable);
}

contract DAGrowPatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
    string constant PATCHED_RUNTIME = "patch/runtime/0x44b06701971637eb4f748ff543472b91fe8c19b1.hex";

    IDAGrowToken constant USDT = IDAGrowToken(0xdAC17F958D2ee523a2206206994597C13D831ec7);
    IDAGrowToken constant DAGR = IDAGrowToken(0xFD06F2eA2A769A7698e3A5eF4a42A41A2cC0d4B9);
    IRetiredRegistry constant OLD_REGISTRY = IRetiredRegistry(0x44B06701971637EB4F748FF543472b91fE8c19B1);
    IDAGrowRegistry constant LIVE_REGISTRY = IDAGrowRegistry(0x9C9D16F619Ef4D5a755c63F49108D701A2147901);
    IRetiredRegistration constant REGISTRATION = IRetiredRegistration(0x69B50BcAc8Ac32016ed437dE7C64472f50FCAAF3);
    IPreSaleLedger constant LEDGER = IPreSaleLedger(0x41E87F6876Ea36D0b428763FD71EC9d43C71810E);
    address constant REWARD_VAULT = 0x235f7326d0f1c0d0945af892fA775d099501D7A9;

    uint256 constant FIRST_ID = 619; // the next id of the retired registry at the fork block
    uint256 constant REGISTRATIONS = 7;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 26_708_455);
        vm.label(address(USDT), "USDT");
        vm.label(address(DAGR), "DAGR");
        vm.label(address(OLD_REGISTRY), "Retired registry");
        vm.label(address(LIVE_REGISTRY), "Live registry");
        vm.label(address(REGISTRATION), "Retired registration");
        vm.label(address(LEDGER), "Pre-sale ledger");
        vm.label(REWARD_VAULT, "Reward vault");
        vm.label(0xA50C34eD2C7D373f5F0B55aB0e3ec1D244AA96eB, "Claim gateway");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(OLD_REGISTRY), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _claimable(uint256 id) internal view returns (uint256 claimable) {
        (,,, claimable) = LEDGER.getUserPortfolio(id);
    }

    function _owed() internal view returns (uint256 total) {
        for (uint256 id = FIRST_ID; id < FIRST_ID + REGISTRATIONS; id++) {
            total += _claimable(id);
        }
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-DAGrow.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original code seven registrations in the retired registry collect the
    /// rewards of the live users who hold ids 619–625.
    function test_vulnerable_exploitTakesOtherUsersRewards() public {
        assertEq(OLD_REGISTRY.userCounter(), FIRST_ID - 1, "next retired-registry id is 619");
        uint256 owedBefore = _owed();
        uint256 vaultBefore = DAGR.balanceOf(REWARD_VAULT);
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);

        Exploit exploit = new Exploit();
        exploit.run();

        uint256 profit = USDT.balanceOf(ATTACKER) - attackerBefore;
        uint256 vaultLoss = vaultBefore - DAGR.balanceOf(REWARD_VAULT);
        emit log_named_decimal_uint("vulnerable: rewards owed to ids 619-625 before (DAGR)", owedBefore, 18);
        emit log_named_decimal_uint("vulnerable: rewards owed to ids 619-625 after (DAGR)", _owed(), 18);
        emit log_named_decimal_uint("vulnerable: reward vault loss (DAGR)", vaultLoss, 18);
        emit log_named_decimal_uint("vulnerable: attacker profit (USDT)", profit, 6);
        emit log_named_uint("vulnerable: retired-registry userCounter after", OLD_REGISTRY.userCounter());

        assertEq(owedBefore, 1_400_945_998_994_836_220_383, "rewards owed before");
        assertEq(_owed(), 0, "vulnerable: the owners' rewards are gone");
        assertEq(vaultLoss, 1_330_898_699_045_094_409_364, "vulnerable: vault loss");
        assertEq(profit, 1_104_113_374, "vulnerable: attacker profit");
        assertEq(OLD_REGISTRY.userCounter(), FIRST_ID - 1 + REGISTRATIONS, "seven colliding ids minted");
        for (uint256 id = FIRST_ID; id < FIRST_ID + REGISTRATIONS; id++) {
            assertTrue(LIVE_REGISTRY.getUserById(id).userAddress != address(exploit), "the attacker never owned the position");
        }
    }

    /// Patched code: the same exploit gets no id from the retired registry. The first regUser()
    /// reverts with "Registry retired", which rolls back the whole transaction. The seven owners
    /// keep their rewards, the vault keeps its DAGR, the attacker gets nothing.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[] memory owedBefore = new uint256[](REGISTRATIONS);
        for (uint256 i; i < REGISTRATIONS; i++) {
            owedBefore[i] = _claimable(FIRST_ID + i);
        }
        uint256 totalBefore = _owed();
        uint256 vaultBefore = DAGR.balanceOf(REWARD_VAULT);
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);

        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("Registry retired"));
        exploit.run();

        emit log_named_decimal_uint("patched: rewards owed to ids 619-625 after (DAGR)", _owed(), 18);
        emit log_named_decimal_uint("patched: reward vault DAGR after", DAGR.balanceOf(REWARD_VAULT), 18);
        emit log_named_decimal_uint("patched: attacker USDT gain", USDT.balanceOf(ATTACKER) - attackerBefore, 6);
        emit log_named_uint("patched: retired-registry userCounter after", OLD_REGISTRY.userCounter());

        assertEq(totalBefore, 1_400_945_998_994_836_220_383, "rewards owed before");
        for (uint256 i; i < REGISTRATIONS; i++) {
            assertEq(_claimable(FIRST_ID + i), owedBefore[i], "patched: an owner's rewards changed");
        }
        assertEq(DAGR.balanceOf(REWARD_VAULT), vaultBefore, "patched: vault DAGR untouched");
        assertEq(USDT.balanceOf(ATTACKER), attackerBefore, "patched: attacker gains nothing");
        assertEq(USDT.balanceOf(address(exploit)), 0, "patched: nothing left in the exploit contract");
        assertEq(DAGR.balanceOf(address(exploit)), 0, "patched: no DAGR reached the exploit contract");
        assertEq(OLD_REGISTRY.userCounter(), FIRST_ID - 1, "patched: no id minted");
    }

    // ------------------------------------------------------------------
    // Functionality on the patched code
    // ------------------------------------------------------------------

    /// The patched registry still serves the users it already has: their records read back
    /// unchanged (same storage layout) and the per-user functions still work through the
    /// whitelisted registration contract. Only new registrations are refused, and a refused
    /// newcomer is not charged the fee.
    ///
    /// The offline fork state holds only the storage slots the attack touched, so no complete
    /// record of a migrated user is available. The test therefore lets alice register on the
    /// ORIGINAL code first (a user who joined while the registry was still open) and applies the
    /// patch afterwards.
    function test_patched_existingUsersStillServed() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        uint256 fee = REGISTRATION.registrationFee();
        deal(address(USDT), alice, fee);
        deal(address(USDT), bob, fee);

        // Original code: alice registers.
        vm.startPrank(alice);
        USDT.approve(address(REGISTRATION), fee);
        REGISTRATION.regUser("dagrow", "alice-before-retirement");
        vm.stopPrank();
        uint256 aliceId = OLD_REGISTRY.userCounter();
        IRetiredRegistry.UserData memory before = OLD_REGISTRY.getUserById(aliceId);
        assertEq(before.userAddress, alice, "alice registered on the original code");

        _applyPatch();

        // Lookups: the record written by the original code reads back the same under the patched code.
        IRetiredRegistry.UserData memory u = OLD_REGISTRY.getUserById(aliceId);
        assertEq(u.userId, aliceId, "userId");
        assertEq(u.userAddress, alice, "userAddress");
        assertEq(u.nftId, before.nftId, "nftId");
        assertEq(u.fuel, 100, "fuel");
        assertEq(u.customName, "alice-before-retirement", "customName");
        assertEq(u.referredBy, 1, "referredBy");
        assertEq(OLD_REGISTRY.getUserByAddressAndNft(alice, u.nftId).userId, aliceId, "lookup by wallet + NFT");
        assertTrue(OLD_REGISTRY.getUserByReferralCode("alice-before-retirement"), "referral code active");
        assertEq(OLD_REGISTRY.userCounter(), aliceId, "counter kept");

        // Per-user write path (setCustomName + deductFuel through the registration contract).
        vm.prank(alice);
        assertTrue(REGISTRATION.updateName("alice-renamed", aliceId), "rename");
        u = OLD_REGISTRY.getUserById(aliceId);
        assertEq(u.customName, "alice-renamed", "new name stored");
        assertEq(u.fuel, 90, "10 fuel deducted for the rename");
        assertTrue(OLD_REGISTRY.getUserByReferralCode("alice-renamed"), "new referral code active");
        assertFalse(OLD_REGISTRY.getUserByReferralCode("alice-before-retirement"), "old referral code retired");
        assertTrue(OLD_REGISTRY.isNameTaken("alice-renamed"), "name taken");

        // New registrations are refused, and the newcomer keeps the fee.
        vm.startPrank(bob);
        USDT.approve(address(REGISTRATION), fee);
        vm.expectRevert(bytes("Registry retired"));
        REGISTRATION.regUser("dagrow", "bob-after-retirement");
        vm.stopPrank();
        assertEq(USDT.balanceOf(bob), fee, "bob keeps his fee");
        assertEq(OLD_REGISTRY.userCounter(), aliceId, "no id minted for bob");
        assertFalse(OLD_REGISTRY.isNameTaken("bob-after-retirement"), "bob not registered");

        emit log_named_uint("patched: existing user id still served", aliceId);
        emit log_named_uint("patched: fuel after rename", u.fuel);
        emit log_named_decimal_uint("patched: refused newcomer keeps (USDT)", USDT.balanceOf(bob), 6);
    }
}
