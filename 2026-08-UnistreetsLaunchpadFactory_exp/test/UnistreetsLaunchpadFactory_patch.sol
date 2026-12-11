// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {UnistreetsLaunchpadFactoryExploit} from "./UnistreetsLaunchpadFactoryExploit.sol";

// Patch verification for the Unistreets LaunchpadFactoryAuto confused-deputy drain (tx#1).
//
// The fix (patch/fix.diff): launch() only forwards an initializePool blob and a
// modifyLiquidities blob whose action plan is MINT_POSITION + SETTLE_PAIR (0x020d), which
// the factory re-encodes itself. The patched runtime in patch/runtime/<address>.hex is the
// patched source compiled with the on-chain contract's exact settings, immutables carried
// over; crypto-training's scripts/build-poc-patch.mjs builds it, and it is the same code the
// EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-08-UnistreetsLaunchpadFactory_exp --match-path test/UnistreetsLaunchpadFactory_patch.sol -vv

struct Params {
    string name;
    string symbol;
    uint256 supply;
    address pairedStock;
    uint256 seedAmount;
    bytes32 salt;
    string description;
    string image;
    string website;
    string twitter;
    bool holdersShare;
}

struct SeedBuys {
    address payAsset;
    uint256 totalPayIn;
    bytes preCommands;
    bytes[] preInputs;
    uint128[] amounts;
    address[] recipients;
}

struct PoolKey {
    address currency0;
    address currency1;
    uint24 fee;
    int24 tickSpacing;
    address hooks;
}

interface ILaunchpadFactoryAuto {
    function launch(Params calldata p, bytes calldata initCalldata, bytes calldata modifyCalldata, SeedBuys calldata sb)
        external
        payable
        returns (address token);
    function predict(bytes32 salt) external view returns (address);
    function positionIdOf(address token) external view returns (uint256);
    function harvest(address token) external;
    function launchesCount() external view returns (uint256);
}

interface IPosM {
    function balanceOf(address owner) external view returns (uint256);
    function ownerOf(uint256 id) external view returns (address);
    function nextTokenId() external view returns (uint256);
    function isApprovedForAll(address owner, address operator) external view returns (bool);
    function getPositionLiquidity(uint256 tokenId) external view returns (uint128);
    function initializePool(PoolKey calldata key, uint160 sqrtPriceX96) external payable returns (int24);
    function modifyLiquidities(bytes calldata unlockData, uint256 deadline) external payable;
    function setApprovalForAll(address operator, bool approved) external;
}

interface IERC20B {
    function balanceOf(address) external view returns (uint256);
}

address constant FACTORY = 0xFB60CD0B36aD4bD839b91767a6Ad9055AB6aD825;
address constant POS_MGR = 0xbD216513d74C8cf14cf4747E6AaA6420FF64ee9e;
address constant POOL_MANAGER = 0x000000000004444c5dc75cB358380D2e3dE08A90;
address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
address constant ATTACKER = 0xc94e23C58b9b2998eDB7ABC8F99393FEaD985076;

contract UnistreetsLaunchpadFactoryPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xfb60cd0b36ad4bd839b91767a6ad9055ab6ad825.hex";
    uint256 constant FORK_BLOCK = 25_692_310; // one block before tx#1
    uint256 constant TX1_USDC = 17_743_907_229; // 17,743.907229 USDC

    ILaunchpadFactoryAuto constant F = ILaunchpadFactoryAuto(FACTORY);
    IPosM constant PM = IPosM(POS_MGR);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(FACTORY, "LaunchpadFactoryAuto");
        vm.label(POS_MGR, "PositionManager");
        vm.label(USDC, "USDC");
    }

    function _applyPatch() internal {
        vm.etch(FACTORY, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (UnistreetsLaunchpadFactoryExploit exploit) {
        vm.prank(ATTACKER, ATTACKER);
        exploit = new UnistreetsLaunchpadFactoryExploit();
    }

    /// Control: the original factory is drained by tx#1's bytecode (7 positions burned).
    function test_vulnerable_exploitBurnsFactoryPositions() public {
        UnistreetsLaunchpadFactoryExploit exploit = _deployExploit();
        uint256 posBefore = PM.balanceOf(FACTORY);
        vm.prank(ATTACKER, ATTACKER);
        exploit.attack();
        uint256 usdc = IERC20B(USDC).balanceOf(address(exploit));
        emit log_named_uint("vulnerable: factory positions before", posBefore);
        emit log_named_uint("vulnerable: factory positions after", PM.balanceOf(FACTORY));
        emit log_named_decimal_uint("vulnerable: USDC to exploit", usdc, 6);
        assertEq(posBefore, 15);
        assertEq(PM.balanceOf(FACTORY), 8, "7 positions burned");
        assertEq(usdc, TX1_USDC, "tx#1 USDC haul");
    }

    /// Patched: the same attack reverts; the factory keeps every position and no USDC moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        UnistreetsLaunchpadFactoryExploit exploit = _deployExploit();
        uint256 posBefore = PM.balanceOf(FACTORY);
        uint256 pmUsdcBefore = IERC20B(USDC).balanceOf(POOL_MANAGER);
        uint256 nextIdBefore = PM.nextTokenId();

        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes("create failed"));
        exploit.attack();

        emit log_named_uint("patched: factory positions before", posBefore);
        emit log_named_uint("patched: factory positions after", PM.balanceOf(FACTORY));
        emit log_named_decimal_uint("patched: USDC to exploit", IERC20B(USDC).balanceOf(address(exploit)), 6);
        assertEq(posBefore, 15);
        assertEq(PM.balanceOf(FACTORY), 15, "factory keeps all 15 positions");
        assertEq(IERC20B(USDC).balanceOf(address(exploit)), 0, "no USDC to the exploit");
        assertEq(IERC20B(USDC).balanceOf(POOL_MANAGER), pmUsdcBefore, "pool liquidity untouched");
        assertEq(PM.nextTokenId(), nextIdBefore, "decoy launch rolled back");
    }

    function _emptySeed() internal pure returns (SeedBuys memory sb) {
        sb.preInputs = new bytes[](0);
        sb.amounts = new uint128[](0);
        sb.recipients = new address[](0);
    }

    function _params(bytes32 salt) internal pure returns (Params memory p) {
        p.name = "Patch Test";
        p.symbol = "PATCH";
        p.supply = 100_000 ether;
        p.pairedStock = WETH;
        p.seedAmount = 100_000 ether;
        p.salt = salt;
    }

    /// Token sorts above WETH, so it is currency1 (the side the honest launch template seeds).
    function _saltAboveWeth() internal view returns (bytes32 salt, address token) {
        for (uint256 i = 1;; i++) {
            salt = keccak256(abi.encode("patch-test", i));
            token = F.predict(salt);
            if (token > WETH) return (salt, token);
        }
    }

    /// Calldata in the exact shape of the factory's honest launches (initializePool +
    /// modifyLiquidities with MINT_POSITION + SETTLE_PAIR, position minted to the factory).
    function _honestCalldata(address token, bytes memory actions)
        internal
        view
        returns (bytes memory initCd, bytes memory modifyCd)
    {
        PoolKey memory key = PoolKey(WETH, token, 10_000, 200, address(0));
        initCd = abi.encodeCall(IPosM.initializePool, (key, uint160(6245370666609448782463159658424)));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            key, int24(27_000), int24(87_000), uint256(1358613523717974700259), uint128(0), uint128(100_000 ether), FACTORY, bytes("")
        );
        params[1] = abi.encode(WETH, token);
        modifyCd = abi.encodeCall(IPosM.modifyLiquidities, (abi.encode(actions, params), block.timestamp + 300));
    }

    /// Patched: an honest launch still mints its LP to the factory, and harvest() still works.
    function test_patched_honestLaunchStillWorks() public {
        _applyPatch();
        (bytes32 salt, address predicted) = _saltAboveWeth();
        (bytes memory initCd, bytes memory modifyCd) = _honestCalldata(predicted, hex"020d");
        uint256 nextId = PM.nextTokenId();
        uint256 launchesBefore = F.launchesCount();

        address launcher = makeAddr("launcher");
        vm.prank(launcher);
        address token = F.launch(_params(salt), initCd, modifyCd, _emptySeed());

        assertEq(token, predicted);
        assertEq(F.positionIdOf(token), nextId, "position id recorded");
        assertEq(PM.ownerOf(nextId), FACTORY, "factory owns the new LP NFT");
        assertEq(PM.getPositionLiquidity(nextId), 1358613523717974700259, "liquidity minted");
        assertEq(PM.balanceOf(FACTORY), 16, "15 old + 1 new position");
        assertEq(F.launchesCount(), launchesBefore + 1);
        emit log_named_uint("patched: honest launch position id", nextId);

        F.harvest(token); // fee collection through the factory still works
        assertEq(PM.ownerOf(nextId), FACTORY);
    }

    /// Patched: other payloads that would act with the factory's authority are refused too.
    function test_patched_rejectsNonMintPlans() public {
        _applyPatch();
        (bytes32 salt, address predicted) = _saltAboveWeth();
        (bytes memory initCd,) = _honestCalldata(predicted, hex"020d");

        // The on-chain payload: a blanket operator grant.
        bytes memory grant = abi.encodeCall(IPosM.setApprovalForAll, (address(this), true));
        vm.expectRevert(bytes("modify: not modifyLiquidities"));
        F.launch(_params(salt), initCd, grant, _emptySeed());

        // modifyLiquidities with a BURN_POSITION + TAKE_PAIR plan (would burn as the factory).
        (, bytes memory burnPlan) = _honestCalldata(predicted, hex"0311");
        vm.expectRevert(bytes("modify: not mint+settle"));
        F.launch(_params(salt), initCd, burnPlan, _emptySeed());

        // The grant smuggled in as the first blob instead.
        (, bytes memory mint) = _honestCalldata(predicted, hex"020d");
        vm.expectRevert(bytes("init: not initializePool"));
        F.launch(_params(salt), grant, mint, _emptySeed());

        assertFalse(PM.isApprovedForAll(FACTORY, address(this)));
        assertEq(PM.balanceOf(FACTORY), 15);
    }
}
