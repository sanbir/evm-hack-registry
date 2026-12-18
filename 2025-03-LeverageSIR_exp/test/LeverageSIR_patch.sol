// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import {AttackerC_A, AttackerC_B, IFS, vault, uniV3PositionsNFT, usdc, wbtc, weth} from "./LeverageSIR_exp.sol";
import "../interface.sol";

// Patch verification for the SIR (Leverage) Vault exploit (Mar 2025).
//
// The fix (patch/fix.diff) is SIR's own commit 4e9d948 in SIR-trading/Core: the swap
// callback returns the minted amount to mint() through transient slot 2 instead of
// slot 1, so slot 1 (what `require(msg.sender == tload(1))` trusts) only ever holds the
// Uniswap pool the Vault chose. The patched runtime in patch/runtime/<address>.hex is
// the patched source (patch/src/src/Vault.sol) compiled with the on-chain contract's
// exact compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-03-LeverageSIR_exp -vv

/// A plain ERC20 with real balances and allowances, for the honest-mint flow.
contract PlainToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;

    function decimals() external pure returns (uint8) {
        return 18;
    }

    function symbol() external pure returns (string memory) {
        return "PT";
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (allowance[from][msg.sender] != type(uint256).max) allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract LeverageSIRPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xb91ae2c8365fd45030aba84a4666c4db074e53e7.hex";

    address attacker = makeAddr("attacker");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22_157_900 - 1);
        vm.label(vault, "SIR Vault");
        _clearDumpPlaceholders();
    }

    /// anvil_state.json records every address the original run created (AttackerC_A/B,
    /// the CREATE2 forwarder, the new pool, the vault-21 APE clone, ...) with code "0x00"
    /// instead of empty code. A one-byte code makes every later CREATE to those addresses
    /// fail (CreateCollision / the Vault's CreateFail), which is why testPoC() in
    /// LeverageSIR_exp.sol fails under _shared/run_poc.sh. None of these addresses has
    /// code on mainnet at the fork block (they are all created by the attack), so we give
    /// them back their real, empty code. Applied identically to the control and patched runs.
    function _clearDumpPlaceholders() internal {
        address[13] memory placeholders = [
            0x9dF0C6b0066D5317aA5b38B36850548DaCCa6B4e, // attacker (makeAddr("attacker"))
            0x959951c51b3e4B4eaa55a13D1d761e14Ad0A1d6a, // AttackerC_A (attacker nonce 0)
            0xD09D9B272020Db6e3841cD8D94E6Aaee16a91df4, // attacker nonce 1
            0xB9622585dAF19caAC5497aba1bC55ccb15E50eFD, // attacker nonce 2
            0x00000000001271551295307aCC16bA1e7E0d4281, // CREATE2 forwarder
            0x3753c7d80FB332D88b26758d11a5D3Ab7a4aFCd7, // vault-21 APE clone
            0x026a84F3B682883fe849d62154c59Bd7be9ee992,
            0x656d7E715a31055335ecC75D749C7A88183E4813,
            0xcf961A3a86c989100B30D8349120D962049e6E7C,
            0xfd2B95254261daD42337ef6340f192E23F39644c,
            0xc978E9D6165CEF8d342a3B3DbB145f1E217B38c6,
            0x8ae27a7C4830539d78127C69B1112a59A5CD45Ad,
            0xE56A978e4Dbf9A9F848B5c60C1B1FB1ee99E7352
        ];
        for (uint256 i; i < placeholders.length; ++i) {
            if (placeholders[i].code.length == 1 && placeholders[i].code[0] == 0x00) vm.etch(placeholders[i], "");
        }
    }

    function _applyPatch() internal {
        vm.etch(vault, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Deploys the two attacker contracts exactly like testPoC() in LeverageSIR_exp.sol
    /// (same deployer, same nonces, so AttackerC_A lands at the address its hardcoded
    /// USDC calldata expects). Leaves the prank active.
    function _deployAttackers() internal returns (AttackerC_A attC_A, AttackerC_B attC_B) {
        vm.startPrank(attacker);
        attC_A = new AttackerC_A();
        attC_B = new AttackerC_B();
        while (address(attC_A) < address(attC_B)) {
            attC_B = new AttackerC_B();
        }
    }

    function _vaultBalances() internal view returns (uint256 u, uint256 b, uint256 e) {
        u = IERC20(usdc).balanceOf(vault);
        b = IERC20(wbtc).balanceOf(vault);
        e = IERC20(weth).balanceOf(vault);
    }

    /// Control: the original Vault is drained (same attack, same fork block).
    function test_vulnerable_vaultDrained() public {
        (uint256 u0, uint256 b0, uint256 e0) = _vaultBalances();
        (AttackerC_A attC_A, AttackerC_B attC_B) = _deployAttackers();
        attC_A.attack(attC_B);
        vm.stopPrank();

        emit log_named_decimal_uint("vulnerable: attacker USDC", IERC20(usdc).balanceOf(attacker), 6);
        emit log_named_decimal_uint("vulnerable: attacker WBTC", IERC20(wbtc).balanceOf(attacker), 8);
        emit log_named_decimal_uint("vulnerable: attacker WETH", IERC20(weth).balanceOf(attacker), 18);
        assertEq(IERC20(usdc).balanceOf(attacker), u0, "all Vault USDC stolen");
        assertEq(IERC20(wbtc).balanceOf(attacker), b0, "all Vault WBTC stolen");
        assertEq(IERC20(weth).balanceOf(attacker), e0, "all Vault WETH stolen");
        (uint256 u1, uint256 b1, uint256 e1) = _vaultBalances();
        assertEq(u1 + b1 + e1, 0, "Vault emptied");
    }

    /// The patched Vault: the same attack reverts and the Vault keeps every token.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 u0, uint256 b0, uint256 e0) = _vaultBalances();
        (AttackerC_A attC_A, AttackerC_B attC_B) = _deployAttackers();

        // The first mint still returns uint160(forwarder), but it lands in slot 2; slot 1
        // keeps the pool address, so neither the forwarder nor AttackerC_A passes
        // `require(msg.sender == tload(1))`. The uncaught WBTC call reverts the attack.
        vm.expectRevert(bytes(""));
        attC_A.attack(attC_B);
        vm.stopPrank();

        (uint256 u1, uint256 b1, uint256 e1) = _vaultBalances();
        emit log_named_decimal_uint("patched: Vault USDC", u1, 6);
        emit log_named_decimal_uint("patched: Vault WBTC", b1, 8);
        emit log_named_decimal_uint("patched: Vault WETH", e1, 18);
        assertEq(u1, u0, "Vault keeps its USDC");
        assertEq(b1, b0, "Vault keeps its WBTC");
        assertEq(e1, e0, "Vault keeps its WETH");
        assertEq(IERC20(usdc).balanceOf(attacker), 0, "attacker gets no USDC");
        assertEq(IERC20(wbtc).balanceOf(attacker), 0, "attacker gets no WBTC");
        assertEq(IERC20(weth).balanceOf(attacker), 0, "attacker gets no WETH");
    }

    /// An honest user mints APE by depositing the debt token (the Uniswap swap path that
    /// carries the result through transient storage) on a fresh vault.
    function _honestDebtTokenMint() internal returns (uint256 minted, uint256 debtSpent, uint256 collateralIn) {
        PlainToken a = new PlainToken();
        PlainToken b = new PlainToken();
        (PlainToken t0, PlainToken t1) = address(a) < address(b) ? (a, b) : (b, a);
        PlainToken debt = t0;
        PlainToken collateral = t1;

        t0.mint(address(this), 1e30);
        t1.mint(address(this), 1e30);
        t0.approve(uniV3PositionsNFT, type(uint256).max);
        t1.approve(uniV3PositionsNFT, type(uint256).max);
        IPoolInitializer(uniV3PositionsNFT).createAndInitializePoolIfNecessary(
            address(t0), address(t1), 100, 79228162514264337593543950336 // price 1
        );
        INonfungiblePositionManager(uniV3PositionsNFT).mint(
            INonfungiblePositionManager.MintParams(
                address(t0), address(t1), 100, -1000, 1000, 1e24, 1e24, 0, 0, address(this), block.timestamp
            )
        );

        IFS.VaultParameters memory params = IFS.VaultParameters(address(debt), address(collateral), 0);
        IFS(vault).initialize(params);

        debt.approve(vault, type(uint256).max);
        uint256 debtBefore = debt.balanceOf(address(this));
        uint256 collBefore = collateral.balanceOf(vault);
        minted = IFS(vault).mint(true, params, 1e18, 1);
        debtSpent = debtBefore - debt.balanceOf(address(this));
        collateralIn = collateral.balanceOf(vault) - collBefore;
    }

    /// The patch keeps minting with the debt token working: the same honest mint returns
    /// the same amount of APE on both versions, and the stale slot 1 is no credential.
    function test_patched_debtTokenMintStillWorks() public {
        uint256 snap = vm.snapshotState();
        (uint256 mintedOrig,,) = _honestDebtTokenMint();
        vm.revertToState(snap);

        _applyPatch();
        (uint256 minted, uint256 debtSpent, uint256 collateralIn) = _honestDebtTokenMint();
        emit log_named_uint("original: APE minted", mintedOrig);
        emit log_named_uint("patched:  APE minted", minted);
        emit log_named_uint("patched:  debt token spent", debtSpent);
        emit log_named_uint("patched:  collateral received by Vault", collateralIn);
        assertGt(minted, 0, "APE minted");
        assertEq(minted, mintedOrig, "patched mint returns the same amount as the original");
        assertEq(debtSpent, 1e18, "the whole debt deposit was swapped");
        assertGt(collateralIn, 0, "Vault received collateral from the swap");

        // After the mint, slot 1 still holds the pool address: anyone else calling the
        // callback is rejected.
        vm.expectRevert(bytes(""));
        IFS(vault).uniswapV3SwapCallback(0, 1, abi.encode(uint256(0)));
    }
}
