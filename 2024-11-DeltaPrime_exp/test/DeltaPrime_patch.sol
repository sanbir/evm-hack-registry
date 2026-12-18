// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {DeltaPrimeExp, FakePairContract} from "./2024-11-DeltaPrime.sol";

// Patch verification for the DeltaPrime (Nov 2024, Arbitrum) claimReward exploit.
//
// The fix (patch/fix.diff): TraderJoeV2Facet.claimReward(ILBPair,uint256[]) starts with
// require(isPairWhitelisted(address(pair)), "TraderJoeV2PoolNotWhitelisted"), the line
// DeltaPrime's published TraderJoeV2Facet has. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain facet's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// The SmartLoan diamond delegatecalls this facet, so etching the facet address patches
// every SmartLoan.
//
// The attack is the Playground's standalone exploit test/2024-11-DeltaPrime.sol
// (DeltaPrimeExp): the DeFiHackLabs inline attack with the RedStone price blob hardcoded.
//
// Run offline: _shared/run_poc.sh 2024-11-DeltaPrime_exp --match-path test/DeltaPrime_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

interface IWETHLike is IERC20Like {
    function deposit() external payable;
}

interface ISmartLoansFactoryLike {
    function createLoan() external returns (address);
}

interface ISmartLoanLike {
    function claimReward(address pair, uint256[] calldata ids) external;
}

interface ILBHookLensLike {
    struct Parameters {
        address hooks;
        bool beforeSwap;
        bool afterSwap;
        bool beforeFlashLoan;
        bool afterFlashLoan;
        bool beforeMint;
        bool afterMint;
        bool beforeBurn;
        bool afterBurn;
        bool beforeBatchTransferFrom;
        bool afterBatchTransferFrom;
    }

    function getHooks(address pair) external view returns (Parameters memory);
}

/// Stands in for a TraderJoe LB hooks rewarder: claim() pays a fixed WETH reward to the loan.
contract MockRewarder {
    IWETHLike internal immutable weth;
    uint256 internal immutable amount;

    constructor(IWETHLike _weth, uint256 _amount) payable {
        weth = _weth;
        amount = _amount;
        _weth.deposit{value: msg.value}();
    }

    function getRewardToken() external view returns (address) {
        return address(weth);
    }

    function claim(address user, uint256[] calldata) external {
        weth.transfer(user, amount);
    }
}

contract DeltaPrimePatchTest is Test {
    address constant FACET = 0xD6002c3f5A53107cb11cC0b8DE5F76f61f18Cb5d; // TraderJoeV2ArbitrumFacet
    IWETHLike constant WETH = IWETHLike(0x82aF49447D8a07e3bd95BD0d56f35241523fBab1);
    address constant WETH_POOL = 0x2E2fE9Bc7904649b65B6373bAF40F9e2E0b883c5; // DeltaPrime WETH lending pool
    address constant BALANCER = 0xBA12222222228d8Ba445958a75a0704d566BF2C8;
    ISmartLoansFactoryLike constant FACTORY = ISmartLoansFactoryLike(0xFf5e3dDaefF411a1dC6CcE00014e4Bca39265c20);
    address constant LB_HOOK_LENS = 0x6124086B90AB910038E607aa1BDD67b284C31c98;
    address constant WHITELISTED_PAIR = 0x500173F418137090dad96421811147b63b448A0f; // pools[0] of the facet's whitelist
    uint256 constant STOLEN = 66_619_545_304_650_988_218;

    string constant PATCHED_RUNTIME = "patch/runtime/0xd6002c3f5a53107cb11cc0b8de5f76f61f18cb5d.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8547", 273_278_741);
        // anvil_state.json was dumped after the attack and holds a 1-byte placeholder (0x00) at the
        // two addresses the attack CREATEs: the SmartLoan the factory deploys next and this test
        // contract's first CREATE. That makes createLoan()/new revert with CreateCollision (the
        // original test/DeltaPrime_exp.sol fails the same way). Clear the placeholders so the
        // fork matches the pre-attack chain (where both addresses were empty).
        vm.etch(0xdE116df15db6F684D26AA5b0ec33aA5bCCb0a9D0, "");
        vm.etch(0x5615dEB798BB3E4dFa0139dFa1b3D433Cc23b72f, "");
        vm.label(FACET, "TraderJoeV2ArbitrumFacet");
        vm.label(address(WETH), "WETH");
        vm.label(WETH_POOL, "WethPool");
        vm.label(BALANCER, "Balancer");
    }

    function _applyPatch() internal {
        vm.etch(FACET, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched facet pays the loan's borrowed WETH out as a "reward".
    function test_vulnerable_exploitDrainsWethPool() public {
        uint256 poolBefore = WETH.balanceOf(WETH_POOL);
        DeltaPrimeExp exp = new DeltaPrimeExp();
        exp.testExploit();
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", WETH.balanceOf(address(exp)), 18);
        emit log_named_decimal_uint("vulnerable: WETH pool lost", poolBefore - WETH.balanceOf(WETH_POOL), 18);
        assertEq(WETH.balanceOf(address(exp)), STOLEN, "attacker keeps the borrowed WETH");
        assertEq(poolBefore - WETH.balanceOf(WETH_POOL), STOLEN, "pool lent out the stolen WETH");
    }

    /// Same attack against the patched facet: the whole transaction reverts, nothing leaves the pool.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBefore = WETH.balanceOf(WETH_POOL);
        uint256 balancerBefore = WETH.balanceOf(BALANCER);
        DeltaPrimeExp exp = new DeltaPrimeExp();
        // claimReward(fakePair) reverts with TraderJoeV2PoolNotWhitelisted inside the exploit's
        // unchecked low-level call; the exploit then holds no WETH to repay Balancer, so its
        // WETH.transfer (and with it the flash loan and the whole attack) reverts.
        vm.expectRevert(bytes("ERC20: transfer amount exceeds balance"));
        exp.testExploit();
        emit log_named_decimal_uint("patched: attacker WETH", WETH.balanceOf(address(exp)), 18);
        emit log_named_decimal_uint("patched: WETH pool balance", WETH.balanceOf(WETH_POOL), 18);
        assertEq(WETH.balanceOf(address(exp)), 0, "attacker gets nothing");
        assertEq(WETH.balanceOf(WETH_POOL), poolBefore, "WETH pool keeps its liquidity");
        assertEq(WETH.balanceOf(BALANCER), balancerBefore, "Balancer untouched");
    }

    /// The patched facet names the reason: a fake pair is not whitelisted.
    function test_patched_fakePairRejected() public {
        _applyPatch();
        ISmartLoanLike loan = ISmartLoanLike(FACTORY.createLoan());
        FakePairContract fake = new FakePairContract();
        uint256[] memory ids = new uint256[](1);
        vm.expectRevert(bytes("TraderJoeV2PoolNotWhitelisted"));
        loan.claimReward(address(fake), ids);
    }

    /// Honest flow: rewards from a whitelisted pair's hooks rewarder still reach the loan owner.
    /// The pair's hooks rewarder is stood in by MockRewarder via a mocked LBHooksLens.getHooks().
    function test_patched_whitelistedPairRewardStillPaid() public {
        _applyPatch();
        ISmartLoanLike loan = ISmartLoanLike(FACTORY.createLoan());
        uint256 reward = 1 ether;
        vm.deal(address(this), reward);
        MockRewarder rewarder = new MockRewarder{value: reward}(WETH, reward);

        ILBHookLensLike.Parameters memory p;
        p.hooks = address(rewarder);
        vm.mockCall(
            LB_HOOK_LENS, abi.encodeWithSelector(ILBHookLensLike.getHooks.selector, WHITELISTED_PAIR), abi.encode(p)
        );

        uint256 ownerBefore = WETH.balanceOf(address(this));
        uint256[] memory ids = new uint256[](1);
        loan.claimReward(WHITELISTED_PAIR, ids);
        emit log_named_decimal_uint("patched: owner received reward", WETH.balanceOf(address(this)) - ownerBefore, 18);
        assertEq(WETH.balanceOf(address(this)) - ownerBefore, reward, "owner receives the reward");
        assertEq(WETH.balanceOf(address(loan)), 0, "loan forwards the whole reward");
    }

    receive() external payable {}
}
