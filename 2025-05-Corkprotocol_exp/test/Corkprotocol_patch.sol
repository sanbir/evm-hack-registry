pragma solidity 0.8.26;

import "forge-std/Test.sol";
import "./Corkprotocol_exp.sol";

// Patch verification for the Cork Protocol exploit (May 2025).
//
// The fix (patch/fix.diff): CorkHook.beforeSwap() gets the `onlyPoolManager` modifier
// that its SafeCallback base already defines, so only the Uniswap V4 PoolManager can
// run the hook's swap logic. The exploit called beforeSwap() directly with forged
// hookData to make the FlashSwapRouter mint the live market's DS for it.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/...) compiled with the on-chain contract's exact compiler settings,
// immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-05-Corkprotocol_exp --match-path test/Corkprotocol_patch.sol -vv

interface ICorkHookView {
    function getAmountIn(address ra, address ct, bool raForCt, uint256 amountOut) external view returns (uint256);
}

contract CorkprotocolPatchTest is Test {
    bytes32 constant MARKET = 0x6b1d373ba0974d7e308529a62e41cec8bac6d71a57a1ba1b5c5bf82f6a9ea07a;
    bytes32 constant SALT = keccak256("cork-patch");
    string constant PATCHED_RUNTIME = "patch/runtime/0x5287e8915445aee78e10190559d8dd21e0e9ea88.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22581020 - 1);
        vm.label(CorkHook, "CorkHook");
        vm.label(ERC1967Proxy, "ModuleCore");
        // anvil_state.json marks the five contracts the attack tx CREATEs (AttackerC, the
        // fake market's LV/CT/DS tokens and its AMM LiquidityToken clone) with a 1-byte
        // placeholder code "0x00", which makes every CREATE in the attack hit CreateCollision
        // (the PoC's own testPoC fails the same way). At the fork block these addresses
        // had no code, so clear the placeholders.
        address[5] memory createdByAttack = [
            0xde9D58D3347f0413772e35A5859559475008583d,
            0x51f70fe94E7ccd9f2efE45a4F2EA3a7AE0c62F8C,
            0x1D2724Ca345e1889CeCDdEfa5f8f83666A442c86,
            0xe8039fb7a195E4654Ed87ec198fE4c5d7Bf17AC2,
            0xCD37a71138B04867d9B237c7A6B720310895a048
        ];
        for (uint256 i; i < createdByAttack.length; ++i) {
            vm.etch(createdByAttack[i], "");
        }
    }

    function _applyPatch() internal {
        vm.etch(CorkHook, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The live market's current CT (ct2) and DS (ds2), exactly as the exploit reads them.
    function _liveCtDs() internal returns (address ct2, address ds2) {
        (address[] memory ct, address[] memory ds) = IERC1967ProxyB(ERC1967Proxy2).getDeployedSwapAssets(
            WstETH, _pa, uint256(493150684700) * 1e6, 7776001, _exchangeRateProvider, uint8(0), uint8(7)
        );
        return (ct[1], ds[1]);
    }

    /// The DeFiHackLabs attack from test/Corkprotocol_exp.sol, unchanged.
    function _attack() internal {
        vm.startPrank(attacker, attacker);
        // CREATE2: the fork state already has code at the plain-CREATE address (CreateCollision)
        AttackerC attC = new AttackerC{salt: SALT}();
        IERC20(WstETH).approve(address(attC), type(uint256).max);
        IERC20(LiquidityToken).approve(address(attC), type(uint256).max);
        attC.attack();
        vm.stopPrank();
    }

    /// Control: on the original hook the PSM's wstETH is drained.
    function test_vulnerable_exploitDrainsPsm() public {
        uint256 attackerBefore = IERC20(WstETH).balanceOf(attacker);
        uint256 psmBefore = IERC20(WstETH).balanceOf(ERC1967Proxy);
        _attack();
        uint256 attackerAfter = IERC20(WstETH).balanceOf(attacker);
        uint256 psmAfter = IERC20(WstETH).balanceOf(ERC1967Proxy);
        emit log_named_decimal_uint("vulnerable: attacker wstETH before", attackerBefore, 18);
        emit log_named_decimal_uint("vulnerable: attacker wstETH after", attackerAfter, 18);
        emit log_named_decimal_uint("vulnerable: ModuleCore wstETH lost", psmBefore - psmAfter, 18);
        assertGt(attackerAfter, attackerBefore + 3_700 ether, "vulnerable PSM should be drained");
    }

    /// The patched hook: the same attack reverts and nobody's wstETH moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = IERC20(WstETH).balanceOf(attacker);
        uint256 psmBefore = IERC20(WstETH).balanceOf(ERC1967Proxy);

        vm.startPrank(attacker, attacker);
        // CREATE2: the fork state already has code at the plain-CREATE address (CreateCollision)
        AttackerC attC = new AttackerC{salt: SALT}();
        IERC20(WstETH).approve(address(attC), type(uint256).max);
        IERC20(LiquidityToken).approve(address(attC), type(uint256).max);
        // The forged beforeSwap() reverts with NotPoolManager() (swallowed by the exploit), so no
        // DS is minted for it: the final returnRaWithCtDs(3,760.88 CT) finds only the 0.002 DS
        // the exploit kept from its own depositPsm and the DS burn fails.
        vm.expectRevert(
            abi.encodeWithSignature(
                "ERC20InsufficientBalance(address,uint256,uint256)", address(attC), 2e15, 3760885365943909071528
            )
        );
        attC.attack();
        vm.stopPrank();

        uint256 attackerAfter = IERC20(WstETH).balanceOf(attacker);
        uint256 psmAfter = IERC20(WstETH).balanceOf(ERC1967Proxy);
        emit log_named_decimal_uint("patched: attacker wstETH before", attackerBefore, 18);
        emit log_named_decimal_uint("patched: attacker wstETH after", attackerAfter, 18);
        emit log_named_decimal_uint("patched: ModuleCore wstETH before", psmBefore, 18);
        emit log_named_decimal_uint("patched: ModuleCore wstETH after", psmAfter, 18);
        assertEq(attackerAfter, attackerBefore, "attacker must not profit");
        assertEq(psmAfter, psmBefore, "PSM backing must stay");
    }

    /// The step the exploit depends on: calling beforeSwap() directly (here inside a real
    /// PoolManager unlock, as the exploit does) now reverts with NotPoolManager().
    function test_patched_directBeforeSwapRejected() public {
        _applyPatch();
        DirectHookCaller caller = new DirectHookCaller();
        vm.expectRevert(abi.encodeWithSignature("NotPoolManager()"));
        caller.callBeforeSwap();
    }

    /// The patch keeps the AMM working: a normal CorkHook.swap() still goes
    /// hook -> PoolManager.unlock -> PoolManager.swap -> beforeSwap (msg.sender = PoolManager).
    function test_patched_swapThroughPoolManagerStillWorks() public {
        _applyPatch();
        (address ct2,) = _liveCtDs();
        address user = makeAddr("user");
        vm.prank(attacker);
        IERC20(WstETH).transfer(user, 0.5 ether);

        uint256 ctOut = 1 ether;
        uint256 quotedIn = ICorkHookView(CorkHook).getAmountIn(WstETH, ct2, true, ctOut);
        uint256 wBefore = IERC20(WstETH).balanceOf(user);

        vm.startPrank(user);
        IERC20(WstETH).approve(CorkHook, type(uint256).max);
        uint256 paid = ICorkHook(CorkHook).swap(WstETH, ct2, 0, ctOut, "");
        vm.stopPrank();

        emit log_named_uint("patched: honest swap paid (wstETH wei)", paid);
        assertEq(IERC20(ct2).balanceOf(user), ctOut, "user receives the CT it bought");
        assertEq(paid, quotedIn, "pays the quoted price");
        assertEq(wBefore - IERC20(WstETH).balanceOf(user), paid, "wstETH debited");
    }
}

/// Calls CorkHook.beforeSwap() itself from inside a PoolManager unlock, the way the
/// exploit's unlockCallback does, without swallowing the result.
contract DirectHookCaller {
    function callBeforeSwap() external {
        IPoolManager(PoolManager).unlock("");
    }

    function unlockCallback(bytes calldata) external returns (bytes memory) {
        PoolKey memory key =
            PoolKey({currency0: WstETH, currency1: address(0xdead), fee: 0, tickSpacing: 1, hooks: address(this)});
        ICorkHook(CorkHook).beforeSwap(
            address(this), key, SwapParams({zeroForOne: true, amountSpecified: 1, sqrtPriceLimitX96: 0}), hex"01"
        );
        return "";
    }
}
