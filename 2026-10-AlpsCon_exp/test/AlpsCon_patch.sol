// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

// The PoC's own attack contract (AlpsConExploit), reused unchanged.
import "./AlpsCon_exp.sol";

// Patch verification for the AlpsCon AI Trade Hub V9 over-claim (BNB Chain, October 2026).
//
// The fix (patch/fix.diff): V9 remembers, per user, how much prior-hub (V8 chain) locked
// credit its last profit checkpoint covered (`checkpointedForeignLockedAmount`, a mapping
// appended after the last state variable). `_calculateUserEarningByShares` pays the
// accumulated `profitPerShare` only on the user's own V9 credits plus the smaller of the
// current prior-hub balance and that checkpointed amount. Prior-hub credits that appeared
// after the last checkpoint (a fresh V6 deposit) earn nothing until a checkpoint has seen
// them, and from then on only the index growth after it.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/AITradeHub/AITradeHubContract.sol) compiled with the on-chain
// contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// vm.signAndAttachDelegation (EIP-7702) needs the Prague hardfork; setUp switches to it
// with the setEvmVersion cheatcode (the folder's foundry.toml says cancun).
//
// Run offline: _shared/run_poc.sh 2026-10-AlpsCon_exp --match-path test/AlpsCon_patch.sol -vv

interface IAlpsHubV9 {
    function purchaseServiceCredits(uint256 amount) external;
    function claimServiceResults() external;
    function performAutomationByUser(address[] calldata users) external;
    function getStats(address user)
        external
        view
        returns (
            uint256 num_contributors,
            uint256 total_pending_amount,
            uint256 total_locked_amount,
            uint256 last_distribute_profit,
            uint256 user_locked_amount,
            uint256 user_pending_amount,
            uint256 user_paid_amount,
            int256 user_earnings,
            uint256 user_current_service_fee,
            uint8 user_payout_type,
            bool enhancedSecurity
        );
}

interface IAlpsHubV9Views {
    function getV8Stats(address wallet)
        external
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256, uint256, int256, uint256, uint8);
}

interface IAlpsHubV6 {
    function purchaseServiceCredits(uint256 amount) external;
    function migrate() external;
}

contract AlpsConPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x9b210da482217afc24074e57f6f8337fe07f0124.hex";

    IERC20 constant USDC = IERC20(0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d);
    IERC20 constant ALPS = IERC20(0x5870357Dfa6A11d3Fe45D775C21eD9ae60Ac4BeF);
    address constant AAVE_V3_POOL = 0x6807dc923806fE8Fd134338EABCA509979a7e0cB;
    address constant HUB_V6 = 0x74F091a719FdD47A95f378C7fb5C3D18a4582405;
    address constant HUB_V9 = 0x9B210Da482217afC24074e57f6F8337fe07F0124;
    address constant WHITELIST = 0x9be357BD175ba6b40Ac20177B237Ec6641e98851;
    address constant ATTACKER = 0x3d9DF7D20D8296286383ffe475aA7b9e548946b2;
    address constant HARDHAT_ACCOUNT = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    uint256 constant HARDHAT_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    uint256 constant FLASH_AMOUNT = 1_027_990 ether;
    uint256 constant EXPECTED_PROFIT = 129_775.607409916739393535 ether;

    // V9 storage (forge inspect of the verified source): config starts at slot 16
    // (owner 16, swapContract 18, payableERC20 20, contributionFee 23); stats starts at
    // slot 27 (profitPerShare 29).
    bytes32 constant OWNER_SLOT = bytes32(uint256(16));
    bytes32 constant SWAP_CONTRACT_SLOT = bytes32(uint256(18));
    bytes32 constant PAYABLE_ERC20_SLOT = bytes32(uint256(20));
    bytes32 constant CONTRIBUTION_FEE_SLOT = bytes32(uint256(23));
    bytes32 constant PROFIT_PER_SHARE_SLOT = bytes32(uint256(29));
    uint256 constant INTEREST_DECIMAL_PRECISION = 1e10;

    AlpsConExploit exploit;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 128_315_187);
        // EIP-7702 delegation needs Prague; the folder's foundry.toml says cancun.
        (bool ok,) = address(vm).call(abi.encodeWithSignature("setEvmVersion(string)", "prague"));
        require(ok, "setEvmVersion(prague) failed: run with --evm-version prague");
        vm.label(HUB_V6, "HubV6");
        vm.label(HUB_V9, "HubV9");
        vm.label(HARDHAT_ACCOUNT, "HardhatAccount");
        vm.label(ATTACKER, "Attacker");
        exploit = new AlpsConExploit();
    }

    function _applyPatch() internal {
        vm.etch(HUB_V9, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's attack, unchanged: EIP-7702-delegate the Hardhat account to AlpsConExploit
    /// and run the flash-loan leg from the attacker EOA.
    function _attack() internal {
        vm.signAndAttachDelegation(address(exploit), HARDHAT_PK);
        vm.prank(ATTACKER);
        AlpsConExploit(HARDHAT_ACCOUNT).run(AAVE_V3_POOL, FLASH_AMOUNT, ATTACKER);
    }

    /// Simulates a distribution of service results: profitPerShare grows by `delta`.
    function _bumpProfitPerShare(int256 delta) internal returns (int256 before) {
        before = int256(uint256(vm.load(HUB_V9, PROFIT_PER_SHARE_SLOT)));
        vm.store(HUB_V9, PROFIT_PER_SHARE_SLOT, bytes32(uint256(before + delta)));
    }

    /// V6 checks SwapContract 0x9be3...9851; V9's config.swapContract is the router 0x7227...1721.
    function _whitelist(address user) internal {
        bytes memory call = abi.encodeWithSignature("isInWhiteList(address)", user);
        vm.mockCall(WHITELIST, call, abi.encode(true));
        vm.mockCall(address(uint160(uint256(vm.load(HUB_V9, SWAP_CONTRACT_SLOT)))), call, abi.encode(true));
    }

    function _owner() internal view returns (address) {
        return address(uint160(uint256(vm.load(HUB_V9, OWNER_SLOT))));
    }

    function _automate(address user) internal {
        address[] memory users = new address[](1);
        users[0] = user;
        vm.prank(_owner());
        IAlpsHubV9(HUB_V9).performAutomationByUser(users);
    }

    function _earnings(address user) internal view returns (int256 e, uint256 locked) {
        (,,,, locked,,, e,,,) = IAlpsHubV9(HUB_V9).getStats(user);
    }

    /// Control: the original V9 pays the fresh V6 deposit the whole historical index.
    function test_vulnerable_overClaimsHistoricalIndex() public {
        uint256 attackerBefore = USDC.balanceOf(ATTACKER);
        uint256 hubBefore = USDC.balanceOf(HUB_V9);
        _attack();
        uint256 gain = USDC.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker USDC gain", gain, 18);
        emit log_named_decimal_uint("vulnerable: V9 USDC lost", hubBefore - USDC.balanceOf(HUB_V9), 18);
        assertApproxEqAbs(gain, EXPECTED_PROFIT, 1 ether, "vulnerable V9 is over-claimed");
    }

    /// Same attack against the patched V9: the claim finds nothing to pay and the whole
    /// flash-loan transaction reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = USDC.balanceOf(ATTACKER);
        uint256 hubBefore = USDC.balanceOf(HUB_V9);

        vm.signAndAttachDelegation(address(exploit), HARDHAT_PK);
        vm.prank(ATTACKER);
        vm.expectRevert(bytes4(keccak256("AITradeHubNoProfitToClaimError()")));
        AlpsConExploit(HARDHAT_ACCOUNT).run(AAVE_V3_POOL, FLASH_AMOUNT, ATTACKER);

        emit log_named_decimal_uint("patched: attacker USDC gain", USDC.balanceOf(ATTACKER) - attackerBefore, 18);
        emit log_named_decimal_uint("patched: V9 USDC balance", USDC.balanceOf(HUB_V9), 18);
        assertEq(USDC.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(USDC.balanceOf(HUB_V9), hubBefore, "V9 keeps its USDC");
    }

    /// The patch keeps V9's own accounting: credits bought on V9 and locked by the owner's
    /// automation earn exactly the index growth after they were locked, and can be claimed.
    function test_patched_newCreditsEarnFutureDistributions() public {
        _applyPatch();
        // The replayed fork state only holds the V9 slots the attack read. A V9 deposit also
        // reads payableERC20 and contributionFee: store their real on-chain values
        // (cast storage 0x9B21...0124 20 / 23 on BSC: ALPS, 80 = 8%).
        vm.store(HUB_V9, PAYABLE_ERC20_SLOT, bytes32(uint256(uint160(address(ALPS)))));
        vm.store(HUB_V9, CONTRIBUTION_FEE_SLOT, bytes32(uint256(80)));
        address alice = makeAddr("alice");
        _whitelist(alice);
        uint256 amount = 100_000 ether;
        deal(address(ALPS), alice, amount);

        vm.startPrank(alice);
        ALPS.approve(HUB_V9, amount);
        IAlpsHubV9(HUB_V9).purchaseServiceCredits(amount);
        vm.stopPrank();
        _automate(alice); // owner automation converts pending credits to locked

        (int256 e0, uint256 locked) = _earnings(alice);
        assertGt(locked, 0, "credits are locked");
        assertEq(e0, 0, "nothing earned before a distribution");

        int256 delta = int256(INTEREST_DECIMAL_PRECISION) / 100; // +0.01 USDC per locked credit
        _bumpProfitPerShare(delta);
        (int256 e1,) = _earnings(alice);
        emit log_named_decimal_uint("alice locked credits", locked, 18);
        emit log_named_decimal_int("alice earnings after distribution", e1, 18);
        assertEq(e1, int256(locked) * delta / int256(INTEREST_DECIMAL_PRECISION), "earns the index growth");

        uint256 before = USDC.balanceOf(alice);
        vm.prank(alice);
        IAlpsHubV9(HUB_V9).claimServiceResults();
        uint256 paid = USDC.balanceOf(alice) - before;
        emit log_named_decimal_uint("alice claimed USDC", paid, 18);
        assertGt(paid, 0, "claim pays out");
        assertLe(paid, uint256(e1), "never more than earned");
    }

    /// Prior-hub credits still earn on V9 once a checkpoint has seen them: a V6 deposit
    /// earns nothing from V9's past index, then exactly the growth after the checkpoint.
    function test_patched_checkpointedPriorHubCreditsEarn() public {
        address bob = makeAddr("bob");
        _whitelist(bob);
        uint256 amount = 100_000 ether;
        deal(address(ALPS), bob, amount);

        vm.startPrank(bob);
        ALPS.approve(HUB_V6, amount);
        IAlpsHubV6(HUB_V6).purchaseServiceCredits(amount);
        IAlpsHubV6(HUB_V6).migrate(); // V6 converts the pending credits to locked
        vm.stopPrank();

        // On the original code V9 already values the fresh V6 credits at its whole index.
        (int256 vulnEarnings, uint256 foreignLocked) = _earnings(bob);
        assertGt(foreignLocked, 0, "V9 sees the V6 credits");

        int256 pps = int256(uint256(vm.load(HUB_V9, PROFIT_PER_SHARE_SLOT)));
        (,,,,,,, int256 v8Earnings,,) = IAlpsHubV9Views(HUB_V9).getV8Stats(bob);
        assertEq(vulnEarnings - v8Earnings, int256(foreignLocked) * pps / int256(INTEREST_DECIMAL_PRECISION), "original: whole V9 index");

        _applyPatch();
        (int256 e0,) = _earnings(bob);
        emit log_named_decimal_uint("bob V6 credits seen by V9", foreignLocked, 18);
        emit log_named_decimal_int("bob V9 earnings, original code", vulnEarnings, 18);
        emit log_named_decimal_int("bob V9 earnings, patched code", e0, 18);
        emit log_named_decimal_int("  of which reported by V8 (V7/V8 index)", v8Earnings, 18);
        assertEq(e0, v8Earnings, "patched: no V9 index on credits V9 never checkpointed");

        _automate(bob); // checkpoint: V9 now covers bob's V6 credits
        (int256 e1,) = _earnings(bob);

        int256 delta = int256(INTEREST_DECIMAL_PRECISION) / 100;
        _bumpProfitPerShare(delta);
        (int256 e2,) = _earnings(bob);
        emit log_named_decimal_int("bob earnings gained from the next distribution", e2 - e1, 18);
        assertEq(e2 - e1, int256(foreignLocked) * delta / int256(INTEREST_DECIMAL_PRECISION), "earns growth after checkpoint");
    }
}
