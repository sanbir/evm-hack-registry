// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-Flashstake.sol";

// Patch verification for the Flashstake burn() reserve-accounting drain (Ethereum mainnet, 2026-12-21).
//
// The fix (patch/fix.diff): Pool.burn() computes the LP's payout from the stored reserves
// (reserveFlashAmount / reserveAltAmount) instead of the pool's raw token balances. FLASH sent
// straight to a pool is in the balance but not in the reserve, so it is no longer paid out and no
// longer deducted from the reserve: a withdrawal takes exactly liquidity / totalSupply of each
// reserve and the stored FLASH reserve cannot be driven to 0.
//
// The four pools the attack drained run the same verified Pool code, and all four are patched.
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's exact
// settings (the original source reproduces the deployed bytecode, so the patched runtime differs
// only by the fix); crypto-training's scripts/build-poc-patch.mjs builds it, and it is the same
// code the EVM Playground runs in "Patched" mode. vm.etch replaces only the code, so every pool
// keeps its storage (reserves, LP balances, token).
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-Flashstake_exp --match-path test/Flashstake_patch.sol -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IPoolView is IToken {
    function reserveFlashAmount() external view returns (uint256);
    function reserveAltAmount() external view returns (uint256);
}

interface IApp {
    function addLiquidityInPool(
        uint256 amountFLASH,
        uint256 amountALT,
        uint256 amountFLASHMin,
        uint256 amountALTMin,
        address token
    ) external;
    function removeLiquidityInPool(uint256 liquidity, address token) external;
}

interface IProtocol {
    function stake(
        uint256 amountIn,
        uint256 expiry,
        address receiver,
        bytes calldata data
    ) external returns (uint256, uint256, bytes32);
}

address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
address constant FLASH = 0x20398aD62bb2D930646d45a6D4292baa0b860C1f;
address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
address constant DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
address constant AMP = 0xfF20817765cB7f73d4bde2e66e067E58D11095C2;
address constant XIO = 0x0f7F961648aE6Db43C75663aC7E5414Eb79b5704;
address constant APP = 0xb0aeae6E204Bd95911EaD25263d7078954fb7fB0;
address constant PROTOCOL = 0x15EB0c763581329C921C8398556EcFf85Cc48275;
address constant POOL_WETH = 0xC9fc5a6007c9801ebae1813D4D03208C4E85be44;
address constant POOL_DAI = 0x3E9cD70b91fB4C52075A3f2C0C5FE73B331f380D;
address constant POOL_AMP = 0x3D32867c030f601e3bFE3A1c86aECbf98a9B9a61;
address constant POOL_XIO = 0x7aAa0bfC458bbd78A1e158Cf7501481005Eb337e;
address constant AMP_WETH_PAIR = 0x08650bb9dc722C9c8C62E79C2BAfA2d3fc5B3293; // Uniswap V2, holds AMP
address constant XIO_WETH_PAIR = 0xE0cc5aFc0FF2c76183416Fb8d1a29f6799FB2cdF; // Uniswap V2, holds XIO

contract Flashstake_patch is Test {
    address constant LP = address(0xA11CE);

    function setUp() public {
        // The block before the attack tx, as in the PoC.
        vm.createSelectFork("http://127.0.0.1:8545", 26_677_835 - 1);
        vm.label(FLASH, "FLASH");
        vm.label(WETH, "WETH");
        vm.label(DAI, "DAI");
        vm.label(AMP, "AMP");
        vm.label(XIO, "XIO");
        vm.label(APP, "FlashApp");
        vm.label(PROTOCOL, "FlashProtocol");
        vm.label(POOL_WETH, "Pool_FLASH_WETH");
        vm.label(POOL_DAI, "Pool_FLASH_DAI");
        vm.label(POOL_AMP, "Pool_FLASH_AMP");
        vm.label(POOL_XIO, "Pool_FLASH_XIO");
        vm.label(ATTACKER, "Attacker");
    }

    function _pools() internal pure returns (address[4] memory) {
        return [POOL_WETH, POOL_DAI, POOL_AMP, POOL_XIO];
    }

    function _tokens() internal pure returns (address[4] memory) {
        return [WETH, DAI, AMP, XIO];
    }

    // One patched runtime per pool, built by build-poc-patch (the four files hold the same code).
    function _patchedRuntimes() internal pure returns (string[4] memory) {
        return [
            "patch/runtime/0xc9fc5a6007c9801ebae1813d4d03208c4e85be44.hex",
            "patch/runtime/0x3e9cd70b91fb4c52075a3f2c0c5fe73b331f380d.hex",
            "patch/runtime/0x3d32867c030f601e3bfe3a1c86aecbf98a9b9a61.hex",
            "patch/runtime/0x7aaa0bfc458bbd78a1e158cf7501481005eb337e.hex"
        ];
    }

    function _applyPatch() internal {
        address[4] memory pools = _pools();
        string[4] memory files = _patchedRuntimes();
        for (uint256 i = 0; i < 4; i++) {
            vm.etch(pools[i], vm.parseBytes(vm.trim(vm.readFile(files[i]))));
        }
    }

    // Give `to` some of a pool's paired token. WETH and DAI are dealt; AMP (partitioned balances)
    // and XIO are moved out of their Uniswap V2 pairs, which hold them in the fork state.
    function _fund(address token, address to, uint256 amount) internal {
        if (token == AMP) {
            vm.prank(AMP_WETH_PAIR);
            IToken(AMP).transfer(to, amount);
        } else if (token == XIO) {
            vm.prank(XIO_WETH_PAIR);
            IToken(XIO).transfer(to, amount);
        } else {
            deal(token, to, amount);
        }
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-Flashstake.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original pools the Playground exploit empties all four of their paired token.
    function test_vulnerable_exploitDrainsPools() public {
        Exploit exploit = new Exploit();
        exploit.run();

        emit log_named_decimal_uint("vulnerable: attacker WETH", IToken(WETH).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: attacker DAI", IToken(DAI).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: attacker AMP", IToken(AMP).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: attacker XIO", IToken(XIO).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: attacker FLASH", IToken(FLASH).balanceOf(ATTACKER), 18);
        assertEq(IToken(WETH).balanceOf(ATTACKER), 1_361_981_547_048_134_992, "WETH drained");
        assertEq(IToken(DAI).balanceOf(ATTACKER), 76_463_405_322_879_485_259, "DAI drained");
        assertEq(IToken(AMP).balanceOf(ATTACKER), 305_200_299_357_180_537_909_124, "AMP drained");
        assertEq(IToken(XIO).balanceOf(ATTACKER), 47_434_900_969_507_338_493_299, "XIO drained");
        assertEq(IToken(FLASH).balanceOf(ATTACKER), 171_555_555_222_239_036_482_829, "FLASH taken");

        address[4] memory pools = _pools();
        address[4] memory tokens = _tokens();
        for (uint256 i = 0; i < 4; i++) {
            assertEq(IToken(tokens[i]).balanceOf(pools[i]), 0, "pool left with no paired token");
            assertEq(IPoolView(pools[i]).reserveAltAmount(), 0, "paired reserve emptied");
        }
    }

    /// Patched pools: the same exploit reverts and every pool keeps its tokens and reserves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        address[4] memory pools = _pools();
        address[4] memory tokens = _tokens();
        uint256[4] memory altBefore;
        uint256[4] memory flashBefore;
        uint256[4] memory reserveAltBefore;
        uint256[4] memory reserveFlashBefore;
        for (uint256 i = 0; i < 4; i++) {
            altBefore[i] = IToken(tokens[i]).balanceOf(pools[i]);
            flashBefore[i] = IToken(FLASH).balanceOf(pools[i]);
            reserveAltBefore[i] = IPoolView(pools[i]).reserveAltAmount();
            reserveFlashBefore[i] = IPoolView(pools[i]).reserveFlashAmount();
        }

        // The offline snapshot holds only the storage the original attack touched. The patched run
        // also reads AMP's error string EC_52_INSUFFICIENT_BALANCE (slot 3), which the verified Amp
        // source initializes to "52" and never writes again; restore that value so the revert carries
        // the reason it has on mainnet. Without it the same transfer reverts with an empty reason.
        vm.store(AMP, bytes32(uint256(3)), 0x3532000000000000000000000000000000000000000000000000000000000004);

        Exploit exploit = new Exploit();
        // No reserve reaches 0, so each dust stake is paid dust and the attacker holds less AMP than
        // the Uniswap V2 flash swap must be repaid with: AMP's transfer reverts with its error code
        // "52" (insufficient balance) and the whole transaction unwinds.
        vm.expectRevert(bytes("52"));
        exploit.run();

        assertEq(IToken(WETH).balanceOf(ATTACKER), 0, "attacker gets no WETH");
        assertEq(IToken(DAI).balanceOf(ATTACKER), 0, "attacker gets no DAI");
        assertEq(IToken(AMP).balanceOf(ATTACKER), 0, "attacker gets no AMP");
        assertEq(IToken(XIO).balanceOf(ATTACKER), 0, "attacker gets no XIO");
        assertEq(IToken(FLASH).balanceOf(ATTACKER), 0, "attacker gets no FLASH");
        for (uint256 i = 0; i < 4; i++) {
            assertEq(IToken(tokens[i]).balanceOf(pools[i]), altBefore[i], "pool keeps its paired token");
            assertEq(IToken(FLASH).balanceOf(pools[i]), flashBefore[i], "pool keeps its FLASH");
            assertEq(IPoolView(pools[i]).reserveAltAmount(), reserveAltBefore[i], "paired reserve untouched");
            assertEq(IPoolView(pools[i]).reserveFlashAmount(), reserveFlashBefore[i], "FLASH reserve untouched");
        }
        emit log_named_decimal_uint("patched: WETH pool keeps WETH", IToken(WETH).balanceOf(POOL_WETH), 18);
    }

    // ------------------------------------------------------------------
    // The attack's key step on its own, against each patched pool
    // ------------------------------------------------------------------

    /// The reserve-zeroing step in isolation, on every pool: add liquidity, push FLASH straight into
    /// the pool sized so the old burn() would pay out exactly reserveFlashAmount, remove the
    /// liquidity, stake dust. On the patched code the pushed FLASH is neither paid back nor deducted:
    /// the stored FLASH reserve returns to its starting value, the stake is paid dust, and the pool
    /// keeps its paired token.
    function test_patched_pushedFlashCannotZeroReserve() public {
        _applyPatch();
        address[4] memory pools = _pools();
        address[4] memory tokens = _tokens();
        for (uint256 i = 0; i < 4; i++) {
            _pushFlashAndWithdraw(IPoolView(pools[i]), tokens[i], 1e12 + i);
        }
    }

    function _pushFlashAndWithdraw(IPoolView pool, address token, uint256 stakeAmount) internal {
        uint256 reserveFlash0 = pool.reserveFlashAmount();
        uint256 reserveAlt0 = pool.reserveAltAmount();

        // Half of the reserves as liquidity (a third of the LP supply), as the exploit's DAI and XIO legs do.
        uint256 addFlash = reserveFlash0 / 2;
        deal(FLASH, LP, addFlash + 3 * reserveFlash0 + stakeAmount);
        _fund(token, LP, reserveAlt0 / 2 + 1);

        vm.startPrank(LP);
        IToken(FLASH).approve(APP, addFlash);
        IToken(token).approve(APP, reserveAlt0 / 2 + 1);
        IApp(APP).addLiquidityInPool(addFlash, reserveAlt0 / 2 + 1, 0, 0, token);

        // The transfer that made the old burn() pay exactly reserveFlashAmount.
        uint256 lp = pool.balanceOf(LP);
        uint256 pushed = (pool.reserveFlashAmount() * pool.totalSupply() + lp - 1) / lp - IToken(FLASH).balanceOf(address(pool));
        IToken(FLASH).transfer(address(pool), pushed);

        uint256 flashBack = IToken(FLASH).balanceOf(LP);
        pool.approve(APP, lp);
        IApp(APP).removeLiquidityInPool(lp, token);
        flashBack = IToken(FLASH).balanceOf(LP) - flashBack;

        // The withdrawal returns the LP's own liquidity, not the FLASH pushed in.
        assertLe(flashBack, addFlash, "no more FLASH back than was added");
        assertApproxEqRel(flashBack, addFlash, 1e12, "the added FLASH comes back");
        // The stored FLASH reserve is back where it started (not 0), and the paired reserve too.
        assertGe(pool.reserveFlashAmount(), reserveFlash0, "FLASH reserve not below its start");
        assertApproxEqRel(pool.reserveFlashAmount(), reserveFlash0, 1e12, "FLASH reserve back at its start");
        assertApproxEqRel(pool.reserveAltAmount(), reserveAlt0, 1e12, "paired reserve back at its start");
        // The pushed FLASH stays in the pool as a donation, outside the reserve.
        assertEq(IToken(FLASH).balanceOf(address(pool)), pool.reserveFlashAmount() + pushed, "pushed FLASH stays in the pool");

        // The dust stake that drained the pool is now paid dust.
        uint256 stakePaid = IToken(token).balanceOf(LP);
        IToken(FLASH).approve(PROTOCOL, stakeAmount);
        IProtocol(PROTOCOL).stake(stakeAmount, 1, APP, abi.encode(token, uint256(0)));
        stakePaid = IToken(token).balanceOf(LP) - stakePaid;
        vm.stopPrank();

        emit log_named_address("pool", address(pool));
        emit log_named_decimal_uint("  FLASH reserve before", reserveFlash0, 18);
        emit log_named_decimal_uint("  FLASH reserve after the withdrawal", pool.reserveFlashAmount(), 18);
        emit log_named_uint("  dust stake paid (wei of the paired token)", stakePaid);
        assertLt(stakePaid, 1e9, "dust stake is paid dust");
        assertGe(IToken(token).balanceOf(address(pool)), reserveAlt0 - 1e9, "pool keeps its paired token");
    }

    // ------------------------------------------------------------------
    // Functionality: honest liquidity providers
    // ------------------------------------------------------------------

    /// An honest LP adds liquidity to each patched pool and withdraws it: the LP gets its tokens back
    /// (to rounding), and every pool's stored reserves still equal its token balances.
    function test_patched_addAndRemoveLiquidityRoundTrip() public {
        _applyPatch();
        address[4] memory pools = _pools();
        address[4] memory tokens = _tokens();
        for (uint256 i = 0; i < 4; i++) {
            _roundTrip(IPoolView(pools[i]), tokens[i]);
        }
        emit log_string("patched: add + remove liquidity round trip works on all four pools");
    }

    function _roundTrip(IPoolView pool, address token) internal {
        uint256 reserveFlash0 = pool.reserveFlashAmount();
        uint256 reserveAlt0 = pool.reserveAltAmount();
        uint256 supply0 = pool.totalSupply();

        uint256 addFlash = reserveFlash0 / 10;
        uint256 addAlt = reserveAlt0 / 10 + 1;
        deal(FLASH, LP, addFlash);
        _fund(token, LP, addAlt);

        vm.startPrank(LP);
        IToken(FLASH).approve(APP, addFlash);
        IToken(token).approve(APP, addAlt);
        IApp(APP).addLiquidityInPool(addFlash, addAlt, 0, 0, token);
        uint256 altSpent = addAlt - IToken(token).balanceOf(LP);
        uint256 lp = pool.balanceOf(LP);
        assertGt(lp, 0, "LP tokens minted");
        assertEq(pool.reserveFlashAmount(), reserveFlash0 + addFlash, "FLASH reserve grows by the deposit");
        assertEq(pool.reserveAltAmount(), reserveAlt0 + altSpent, "paired reserve grows by the deposit");

        uint256 altBack = IToken(token).balanceOf(LP);
        pool.approve(APP, lp);
        IApp(APP).removeLiquidityInPool(lp, token);
        vm.stopPrank();
        uint256 flashBack = IToken(FLASH).balanceOf(LP); // all of the dealt FLASH went into the pool
        altBack = IToken(token).balanceOf(LP) - altBack;

        assertLe(flashBack, addFlash, "no more FLASH back than deposited");
        assertLe(altBack, altSpent, "no more paired token back than deposited");
        assertApproxEqRel(flashBack, addFlash, 1e12, "FLASH comes back");
        assertApproxEqRel(altBack, altSpent, 1e12, "paired token comes back");
        assertEq(pool.balanceOf(LP), 0, "LP tokens burned");
        assertEq(pool.totalSupply(), supply0, "LP supply back at its start");
        // Reserves and balances stay in step, as they were at the fork block.
        assertEq(pool.reserveFlashAmount(), IToken(FLASH).balanceOf(address(pool)), "FLASH reserve == balance");
        assertEq(pool.reserveAltAmount(), IToken(token).balanceOf(address(pool)), "paired reserve == balance");
    }
}
