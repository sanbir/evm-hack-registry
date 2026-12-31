// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {Exploit, ILYNFIToken, ILYNFIPair, ILYNFIFactory, ILYNFIMasterChef} from "./2026-12-LYNFI.sol";

// Patch verification for the LYNFI MasterChef permissionless migrate() (Ethereum, 2026-12-24).
//
// The fix (patch/fix.diff): MasterChef.migrate() gets the contract's existing onlyOwner modifier.
// It was the only function that moves a pool's whole staked LP and yet anyone could call it, at a
// moment of their choosing: here, right after the attacker had seeded the new factory's pairs at a
// skewed price and sized its own liquidity so that the LP-count check passes. With the modifier the
// attacker's migrate(1) reverts before the chef approves any LP. No storage, constructor or
// interface change. patch/runtime/<address>.hex is the patched source compiled with the on-chain
// contract's exact settings (solc 0.6.12; the original source reproduces the deployed bytecode);
// crypto-training's scripts/build-poc-patch.mjs builds it, and it is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-LYNFI_exp --match-path test/LYNFI_patch.sol -vv

interface IChefView {
    function owner() external view returns (address);
    function migrator() external view returns (address);
    function poolInfo(uint256 pid)
        external
        view
        returns (address lpToken, uint256 allocPoint, uint256 lastRewardBlock, uint256 accSushiPerShare);
}

contract LYNFIPatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address constant UNI = 0x1f9840a85d5aF5bf1D1762F925BDADdC4201F984;
    address constant VICTIM_CHEF = 0xDF8b5A14E222ce0E3B8b83c4fEa40fecD1F8Ae2B;
    address constant VICTIM_MIGRATOR = 0x0B25B1d194af9D11E6633609781e54Ad27382048;
    address constant NEW_FACTORY = 0xD2bDcdc8bCe4Bd45bfC5A3Dfa6543f5767823a73;
    ILYNFIPair constant UNI_WETH = ILYNFIPair(0xd3d2E2692501A5c9Ca623199D38826e513033a17); // pool 1
    ILYNFIPair constant WETH_USDT = ILYNFIPair(0x0d4a11d5EEaaC28EC3F61d100daF4d40471f1852); // pool 0

    // The chef's real owner at the fork block: `cast storage <VICTIM_CHEF> 0 --block 26703016`
    // (slot 0 = Ownable._owner). The offline anvil state only holds the slots the original attack
    // touched, and the vulnerable migrate() never reads the owner, so setUp() writes it back.
    address constant CHEF_OWNER = 0xFe955208dDE41C3CE8FAE4ad0c017b7f0bC5188c;

    string constant PATCHED_RUNTIME = "patch/runtime/0xdf8b5a14e222ce0e3b8b83c4fea40fecd1f8ae2b.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 26_703_016);
        vm.store(VICTIM_CHEF, bytes32(uint256(0)), bytes32(uint256(uint160(CHEF_OWNER))));
        vm.label(WETH, "WETH");
        vm.label(USDT, "USDT");
        vm.label(UNI, "UNI");
        vm.label(VICTIM_CHEF, "LYNFI MasterChef (victim)");
        vm.label(VICTIM_MIGRATOR, "Victim's Migrator");
        vm.label(NEW_FACTORY, "New factory");
        vm.label(address(UNI_WETH), "UniswapV2 UNI/WETH");
        vm.label(address(WETH_USDT), "UniswapV2 WETH/USDT");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(VICTIM_CHEF, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // Token amounts that the chef's LP balance of `pair` redeems for.
    function _underlying(ILYNFIPair pair) internal view returns (uint256 amount0, uint256 amount1) {
        uint256 lp = pair.balanceOf(VICTIM_CHEF);
        uint256 supply = pair.totalSupply();
        amount0 = lp * ILYNFIToken(pair.token0()).balanceOf(address(pair)) / supply;
        amount1 = lp * ILYNFIToken(pair.token1()).balanceOf(address(pair)) / supply;
    }

    function _poolLp(uint256 pid) internal view returns (address lpToken) {
        (lpToken,,,) = IChefView(VICTIM_CHEF).poolInfo(pid);
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-LYNFI.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original code the Playground exploit migrates both pools into its skewed
    /// pairs. The chef keeps the same LP count, but that LP now redeems for about half the WETH
    /// (pool 1) and half the USDT (pool 0), and the attacker keeps the difference.
    function test_vulnerable_migrateHalvesStakersLp() public {
        uint256 ethBefore = ATTACKER.balance;
        uint256 usdtBefore = ILYNFIToken(USDT).balanceOf(ATTACKER);
        uint256 uniBefore = ILYNFIToken(UNI).balanceOf(ATTACKER);
        (, uint256 pool1Weth) = _underlying(UNI_WETH);
        (, uint256 pool0Usdt) = _underlying(WETH_USDT);
        uint256 lp1 = UNI_WETH.balanceOf(VICTIM_CHEF);
        uint256 lp0 = WETH_USDT.balanceOf(VICTIM_CHEF);

        Exploit exploit = new Exploit();
        exploit.run{value: 0.000_02 ether}();

        ILYNFIPair newUniWeth = ILYNFIPair(ILYNFIFactory(NEW_FACTORY).getPair(UNI, WETH));
        ILYNFIPair newWethUsdt = ILYNFIPair(ILYNFIFactory(NEW_FACTORY).getPair(WETH, USDT));
        (, uint256 pool1WethAfter) = _underlying(newUniWeth);
        (, uint256 pool0UsdtAfter) = _underlying(newWethUsdt);
        emit log_named_decimal_uint("vulnerable: attacker ETH gain", ATTACKER.balance - ethBefore, 18);
        emit log_named_decimal_uint("vulnerable: attacker USDT gain", ILYNFIToken(USDT).balanceOf(ATTACKER) - usdtBefore, 6);
        emit log_named_decimal_uint("vulnerable: attacker UNI gain", ILYNFIToken(UNI).balanceOf(ATTACKER) - uniBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool 1 stakers' WETH before", pool1Weth, 18);
        emit log_named_decimal_uint("vulnerable: pool 1 stakers' WETH after ", pool1WethAfter, 18);
        emit log_named_decimal_uint("vulnerable: pool 0 stakers' USDT before", pool0Usdt, 6);
        emit log_named_decimal_uint("vulnerable: pool 0 stakers' USDT after ", pool0UsdtAfter, 6);

        // The 0.00002 ETH the attack starts with comes from this test, so the attacker's ETH gain
        // is the on-chain 0.530866510445067469 profit plus that 0.00002.
        assertEq(ATTACKER.balance - ethBefore, 530_886_510_445_067_469, "ETH sent to the attacker");
        assertEq(ILYNFIToken(USDT).balanceOf(ATTACKER) - usdtBefore, 550_038_086, "USDT profit");
        assertEq(ILYNFIToken(UNI).balanceOf(ATTACKER) - uniBefore, 184_396_644_988_300_343, "UNI profit");
        // Same LP count (the only thing migrate() checks), now in the attacker-seeded pairs...
        assertEq(_poolLp(1), address(newUniWeth), "pool 1 now points at the new pair");
        assertEq(_poolLp(0), address(newWethUsdt), "pool 0 now points at the new pair");
        assertEq(newUniWeth.balanceOf(VICTIM_CHEF), lp1, "pool 1 LP count unchanged");
        assertEq(newWethUsdt.balanceOf(VICTIM_CHEF), lp0, "pool 0 LP count unchanged");
        // ...worth about half.
        assertEq(pool1WethAfter, 621_038_874_859_668_252, "pool 1 WETH after");
        assertEq(pool0UsdtAfter, 558_872_229, "pool 0 USDT after");
        assertLt(pool1WethAfter * 100, pool1Weth * 54, "pool 1 lost about half its WETH");
        assertLt(pool0UsdtAfter * 100, pool0Usdt * 51, "pool 0 lost about half its USDT");
    }

    /// Patched code: the same exploit reaches VICTIM_CHEF.migrate(1) and is rejected by onlyOwner.
    /// The revert unwinds both flash loans and the pair seeding; the chef still holds its Uniswap
    /// V2 LP, worth exactly what it was, and the attacker gets nothing.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 ethBefore = ATTACKER.balance;
        uint256 usdtBefore = ILYNFIToken(USDT).balanceOf(ATTACKER);
        uint256 uniBefore = ILYNFIToken(UNI).balanceOf(ATTACKER);
        (uint256 pool1Uni, uint256 pool1Weth) = _underlying(UNI_WETH);
        (uint256 pool0Weth, uint256 pool0Usdt) = _underlying(WETH_USDT);
        uint256 lp1 = UNI_WETH.balanceOf(VICTIM_CHEF);
        uint256 lp0 = WETH_USDT.balanceOf(VICTIM_CHEF);

        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        exploit.run{value: 0.000_02 ether}();

        (uint256 pool1UniAfter, uint256 pool1WethAfter) = _underlying(UNI_WETH);
        (uint256 pool0WethAfter, uint256 pool0UsdtAfter) = _underlying(WETH_USDT);
        emit log_named_decimal_uint("patched: attacker USDT gain", ILYNFIToken(USDT).balanceOf(ATTACKER) - usdtBefore, 6);
        emit log_named_decimal_uint("patched: pool 1 stakers' WETH after", pool1WethAfter, 18);
        emit log_named_decimal_uint("patched: pool 0 stakers' USDT after", pool0UsdtAfter, 6);

        // The attacker gains nothing in any of the three tokens.
        assertEq(ATTACKER.balance, ethBefore, "patched: no ETH to the attacker");
        assertEq(ILYNFIToken(USDT).balanceOf(ATTACKER), usdtBefore, "patched: no USDT to the attacker");
        assertEq(ILYNFIToken(UNI).balanceOf(ATTACKER), uniBefore, "patched: no UNI to the attacker");
        // The stakers' LP never left the Uniswap V2 pairs and redeems for the same amounts.
        assertEq(_poolLp(1), address(UNI_WETH), "patched: pool 1 still the Uniswap V2 pair");
        assertEq(_poolLp(0), address(WETH_USDT), "patched: pool 0 still the Uniswap V2 pair");
        assertEq(UNI_WETH.balanceOf(VICTIM_CHEF), lp1, "patched: pool 1 LP untouched");
        assertEq(WETH_USDT.balanceOf(VICTIM_CHEF), lp0, "patched: pool 0 LP untouched");
        assertEq(pool1UniAfter, pool1Uni, "patched: pool 1 UNI unchanged");
        assertEq(pool1WethAfter, pool1Weth, "patched: pool 1 WETH unchanged");
        assertEq(pool0WethAfter, pool0Weth, "patched: pool 0 WETH unchanged");
        assertEq(pool0UsdtAfter, pool0Usdt, "patched: pool 0 USDT unchanged");
        // The seeding through the sister chef was rolled back with the rest of the transaction.
        assertEq(ILYNFIFactory(NEW_FACTORY).getPair(UNI, WETH), address(0), "patched: no new UNI/WETH pair");
        assertEq(ILYNFIFactory(NEW_FACTORY).getPair(WETH, USDT), address(0), "patched: no new WETH/USDT pair");
    }

    // ------------------------------------------------------------------
    // Functionality on the patched code
    // ------------------------------------------------------------------

    /// migrate() still works for the owner. The migration design needs the new factory's
    /// migrator() to be this chef's Migrator, so that the Migrator makes each pair's first mint and
    /// receives exactly the old LP amount. On chain it pointed at the sister chef's Migrator instead
    /// (so an honest migration of this chef could not even start); the test first makes the write
    /// that the factory's setMigrator(<this chef's Migrator>) would make, then has the owner migrate
    /// both pools. Each pool ends with the same LP count, and that LP is the whole supply of a new
    /// pair holding the tokens burned out of Uniswap: the stakers' value moves across intact.
    function test_patched_ownerCanStillMigrate() public {
        _applyPatch();
        assertEq(IChefView(VICTIM_CHEF).owner(), CHEF_OWNER, "owner() reads the real owner");
        assertEq(IChefView(VICTIM_CHEF).migrator(), VICTIM_MIGRATOR, "the chef's migrator is unchanged");
        // UniswapV2Factory (new factory) slot 2 = migrator.
        vm.store(NEW_FACTORY, bytes32(uint256(2)), bytes32(uint256(uint160(VICTIM_MIGRATOR))));

        _ownerMigrates(1, UNI_WETH, 18, 18);
        _ownerMigrates(0, WETH_USDT, 18, 6);
    }

    function _ownerMigrates(uint256 pid, ILYNFIPair oldPair, uint8 dec0, uint8 dec1) internal {
        uint256 lp = oldPair.balanceOf(VICTIM_CHEF);
        (uint256 before0, uint256 before1) = _underlying(oldPair);

        vm.prank(CHEF_OWNER);
        ILYNFIMasterChef(VICTIM_CHEF).migrate(pid);

        ILYNFIPair newPair = ILYNFIPair(ILYNFIFactory(NEW_FACTORY).getPair(oldPair.token0(), oldPair.token1()));
        (uint256 after0, uint256 after1) = _underlying(newPair);
        emit log_named_uint("patched: owner migrated pool", pid);
        emit log_named_decimal_uint("  token0 before", before0, dec0);
        emit log_named_decimal_uint("  token0 after ", after0, dec0);
        emit log_named_decimal_uint("  token1 before", before1, dec1);
        emit log_named_decimal_uint("  token1 after ", after1, dec1);

        assertTrue(address(newPair) != address(0), "new pair created");
        assertEq(_poolLp(pid), address(newPair), "pool points at the new pair");
        assertEq(oldPair.balanceOf(VICTIM_CHEF), 0, "old LP handed over");
        assertEq(newPair.balanceOf(VICTIM_CHEF), lp, "same LP count");
        assertEq(newPair.totalSupply(), lp, "the chef holds the new pair's whole supply");
        // Uniswap V2 mints its protocol fee before the burn, so the burn pays out marginally less
        // than the pro-rata figure computed beforehand; allow 0.01%.
        assertLe(after0, before0, "token0 not created from nothing");
        assertLe(after1, before1, "token1 not created from nothing");
        assertGe(after0 * 10_000, before0 * 9_999, "token0 value preserved");
        assertGe(after1 * 10_000, before1 * 9_999, "token1 value preserved");
    }

    /// Nobody but the owner can migrate, even in the configuration where a migration succeeds.
    function test_patched_strangerCannotMigrate() public {
        _applyPatch();
        vm.store(NEW_FACTORY, bytes32(uint256(2)), bytes32(uint256(uint160(VICTIM_MIGRATOR))));
        uint256 lp1 = UNI_WETH.balanceOf(VICTIM_CHEF);
        uint256 lp0 = WETH_USDT.balanceOf(VICTIM_CHEF);

        address stranger = makeAddr("stranger");
        vm.startPrank(stranger);
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        ILYNFIMasterChef(VICTIM_CHEF).migrate(1);
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        ILYNFIMasterChef(VICTIM_CHEF).migrate(0);
        vm.stopPrank();

        assertEq(UNI_WETH.balanceOf(VICTIM_CHEF), lp1, "pool 1 LP untouched");
        assertEq(WETH_USDT.balanceOf(VICTIM_CHEF), lp0, "pool 0 LP untouched");
        assertEq(_poolLp(1), address(UNI_WETH), "pool 1 unchanged");
        assertEq(_poolLp(0), address(WETH_USDT), "pool 0 unchanged");
    }
}
