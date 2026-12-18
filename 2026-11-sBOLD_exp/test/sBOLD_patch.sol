// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import "./2026-11-sBOLD.sol";

// Patch verification for the sBOLD swap-verification drain (Nov 2026).
//
// The fix (patch/fix.diff): SwapLogic._execute records the collateral balance before the
// adapter call, resets the adapter's allowance to zero after it, and reverts with
// CollateralNotSpent unless exactly `_inAmount` of the collateral left the vault. The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with
// the on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-11-sBOLD_exp --match-path test/sBOLD_patch.sol -vv

interface IVaultView {
    function totalAssets() external view returns (uint256);
    function getSBoldRate() external view returns (uint256);
    function swap(SwapData[] calldata, address) external;
}

interface IAllowance {
    function allowance(address, address) external view returns (uint256);
}

/// An honest 1inch executor: it receives the vault's collateral and pays BOLD for it.
contract HonestExecutor {
    address constant ONEINCH = 0x111111125421cA6dc452d289314280a0f8842A65;
    IERC20 constant BOLD = IERC20(0x6440f144b7e50D6a8439336510312d2F54beB01D);
    uint256 public deliver;

    constructor(uint256 _deliver) { deliver = _deliver; }

    function execute(address) external payable returns (uint256) {
        require(msg.sender == ONEINCH, "exec");
        BOLD.transfer(ONEINCH, deliver);
        return deliver;
    }
}

contract sBOLDPatchTest is Test {
    address constant SBOLD = 0x50Bd66D59911F5e086Ec87aE43C811e0D059DD11;
    address constant ONEINCH = 0x111111125421cA6dc452d289314280a0f8842A65;
    address constant SP_WETH = 0x5721cbbd64fc7Ae3Ef44A0A3F9a790A9264Cf9BF;
    IERC20 constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IERC20 constant WSTETH = IERC20(0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0);
    IERC20 constant RETH = IERC20(0xae78736Cd615f374D3085123A210448E74Fc6393);
    IERC20 constant BOLD = IERC20(0x6440f144b7e50D6a8439336510312d2F54beB01D);
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 constant FORK_BLOCK = 26441928;
    string constant PATCHED_RUNTIME = "patch/runtime/0x50bd66d59911f5e086ec87ae43c811e0d059dd11.hex";
    bytes4 constant COLLATERAL_NOT_SPENT = bytes4(keccak256("CollateralNotSpent(uint256,uint256)"));

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(SBOLD, "sBOLD");
    }

    function _applyPatch() internal {
        vm.etch(SBOLD, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The Playground exploit from test/2026-11-sBOLD.sol, unchanged.
    function _attack() internal returns (Exploit exploit) {
        exploit = new Exploit();
        vm.deal(address(this), 1e12);
        exploit.run{value: 1e12}();
    }

    /// Control: the unpatched vault is drained (same exploit, same fork block).
    function test_vulnerable_exploitDrainsVault() public {
        uint256 ta0 = IVaultView(SBOLD).totalAssets();
        _attack();
        uint256 ta1 = IVaultView(SBOLD).totalAssets();
        emit log_named_decimal_uint("vulnerable: attacker WETH  ", WETH.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: attacker wstETH", WSTETH.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: attacker rETH  ", RETH.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: sBOLD totalAssets before", ta0, 18);
        emit log_named_decimal_uint("vulnerable: sBOLD totalAssets after ", ta1, 18);
        assertEq(WETH.balanceOf(ATTACKER), 4219135442551128639, "WETH profit");
        assertEq(WSTETH.balanceOf(ATTACKER), 5768363658222702678, "wstETH profit");
        assertEq(RETH.balanceOf(ATTACKER), 388632737229426117, "rETH profit");
        assertLt(ta1, ta0, "vault drained");
    }

    /// The patched vault: the first fake swap reverts and nothing leaves the vault.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 ta0 = IVaultView(SBOLD).totalAssets();
        uint256 rate0 = IVaultView(SBOLD).getSBoldRate();
        uint256 boldSupply0 = BOLD.balanceOf(SBOLD);

        Exploit exploit = new Exploit();
        vm.deal(address(this), 1e12);
        // swap1: the vault held 4 WETH before the 1inch call and still holds 4 WETH after it.
        vm.expectRevert(abi.encodeWithSelector(COLLATERAL_NOT_SPENT, 4 ether, 4 ether));
        exploit.run{value: 1e12}();

        emit log_named_decimal_uint("patched: sBOLD totalAssets before", ta0, 18);
        emit log_named_decimal_uint("patched: sBOLD totalAssets after ", IVaultView(SBOLD).totalAssets(), 18);
        assertEq(WETH.balanceOf(ATTACKER), 0, "no WETH profit");
        assertEq(WSTETH.balanceOf(ATTACKER), 0, "no wstETH profit");
        assertEq(RETH.balanceOf(ATTACKER), 0, "no rETH profit");
        assertEq(IVaultView(SBOLD).totalAssets(), ta0, "vault assets unchanged");
        assertEq(IVaultView(SBOLD).getSBoldRate(), rate0, "share price unchanged");
        assertEq(BOLD.balanceOf(SBOLD), boldSupply0, "vault BOLD unchanged");
    }

    /// The patch keeps swap() working: an honest swap that really sells the collateral passes,
    /// and no allowance is left behind for the adapter.
    function test_patched_honestSwapSpendsCollateral() public {
        _applyPatch();
        // The vault holds 4 WETH of collateral to sell (as stability-pool gains would leave it).
        deal(address(WETH), SBOLD, WETH.balanceOf(SBOLD) + 4 ether);

        HonestExecutor executor = new HonestExecutor(8_000 ether); // pays ~market BOLD for 4 WETH
        deal(address(BOLD), address(executor), 8_000 ether);

        IAggregationRouterV6.SwapDescription memory desc = IAggregationRouterV6.SwapDescription({
            srcToken: address(WETH),
            dstToken: address(BOLD),
            srcReceiver: payable(address(executor)),
            dstReceiver: payable(SBOLD),
            amount: 4 ether,
            minReturnAmount: 1,
            flags: 0
        });
        SwapData[] memory sd = new SwapData[](1);
        sd[0] = SwapData({
            sp: SP_WETH,
            balance: 4 ether,
            data: abi.encodeWithSelector(IAggregationRouterV6.swap.selector, address(executor), desc, bytes(""))
        });

        uint256 ta0 = IVaultView(SBOLD).totalAssets();
        address keeper = makeAddr("keeper");
        vm.prank(keeper);
        IVaultView(SBOLD).swap(sd, keeper);

        emit log_named_decimal_uint("patched: executor received WETH", WETH.balanceOf(address(executor)), 18);
        emit log_named_decimal_uint("patched: totalAssets before   ", ta0, 18);
        emit log_named_decimal_uint("patched: totalAssets after    ", IVaultView(SBOLD).totalAssets(), 18);
        assertEq(WETH.balanceOf(address(executor)), 4 ether, "collateral sold");
        assertEq(BOLD.balanceOf(address(executor)), 0, "BOLD paid");
        assertEq(IAllowance(address(WETH)).allowance(SBOLD, ONEINCH), 0, "no leftover approval");
        assertGt(IVaultView(SBOLD).totalAssets(), ta0, "BOLD from the sale is deposited");
    }
}
