// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {Attacker, REAL_EXPLOITER, EST, WBNB_ADDR, PANCAKE_ROUTER_2} from "./EST_exp.sol";

// Patch verification for the EST / BNBDeposit exploit (BSC, March 2026).
//
// The fix (patch/fix.diff): ESTToken no longer records a "pending sell burn" when EST is
// sent to the pair, and no longer burns that amount out of the pair's balance (followed by
// sync()) on the next transfer. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/ESTToken.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the
// same code the EVM Playground runs in "Patched" mode.
//
// vm.signAndAttachDelegation (EIP-7702) needs the Prague hardfork; setUp switches to it
// with the setEvmVersion cheatcode (the folder's foundry.toml says cancun).
//
// Run: _shared/run_poc.sh 2026-03-EST_exp -vv

interface IPairLike {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
    function balanceOf(address) external view returns (uint256);
}

interface IESTLike {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
    function uniswapV2Pair() external view returns (address);
    function depositContract() external view returns (address);
}

interface IWBNBLike {
    function balanceOf(address) external view returns (uint256);
}

interface IBNBDepositLike {
    function deposit() external payable;
    function maxDeposit() external view returns (uint256);
    function totalLP() external view returns (uint256);
}

interface IRouterLike {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

contract ESTPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xd4524be41cd452576ab9ff7b68a0b89af8498a91.hex";

    IESTLike constant est = IESTLike(EST);
    IWBNBLike constant wbnb = IWBNBLike(WBNB_ADDR);
    address pair;
    address bnbDeposit;

    address attacker;
    uint256 attackerKey;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 89_060_337 - 1);
        // EIP-7702 delegation needs Prague; the folder's foundry.toml says cancun.
        (bool ok,) = address(vm).call(abi.encodeWithSignature("setEvmVersion(string)", "prague"));
        require(ok);
        pair = est.uniswapV2Pair();
        bnbDeposit = est.depositContract();
        vm.label(EST, "EST");
        vm.label(pair, "PancakePair");
        vm.label(bnbDeposit, "BNBDeposit");
        (attacker, attackerKey) = makeAddrAndKey("FakeExploiter");
    }

    function _applyPatch() internal {
        vm.etch(EST, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The DeFiHackLabs attack from test/EST_exp.sol (its Attacker contract, unchanged): seed 2 EST,
    /// delegate the EOA to Attacker (EIP-7702) and run start(20,000 WBNB).
    function _prepareAttack() internal {
        vm.prank(REAL_EXPLOITER);
        est.transfer(attacker, 2 ether);
        vm.startPrank(attacker, attacker);
        // CREATE2 with a fixed salt: the plain CREATE address of this test contract already has
        // code in anvil_state.json (CreateCollision, the reason test/EST_exp.sol fails offline).
        vm.signAndAttachDelegation(address(new Attacker{salt: bytes32(uint256(0xE57))}()), attackerKey);
    }

    /// Control: the original ESTToken lets the attack drain the pool's WBNB.
    function test_vulnerable_exploitDrainsPoolWBNB() public {
        uint256 poolBefore = wbnb.balanceOf(pair);
        _prepareAttack();
        Attacker(payable(attacker)).start(20_000 ether);
        vm.stopPrank();

        uint256 profit = wbnb.balanceOf(attacker);
        emit log_named_decimal_uint("vulnerable: pool WBNB before", poolBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool WBNB after", wbnb.balanceOf(pair), 18);
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        assertGt(profit, 150 ether, "vulnerable EST: attacker walks off with the pool's WBNB");
        assertLt(wbnb.balanceOf(pair), 1 ether, "vulnerable EST: pool WBNB side drained");
    }

    /// Patched: the same attack reverts (the attacker runs out of EST in the skim loop because
    /// the pool's EST reserve is no longer burned away), and the pool keeps its WBNB.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        _prepareAttack();
        // Snapshot after the 2-EST seed transfer (that transfer fires EST's hourly 0.08% LP auto-burn,
        // which is unrelated to the attack and happens identically on both versions).
        uint256 poolWbnbBefore = wbnb.balanceOf(pair);
        uint256 poolEstBefore = est.balanceOf(pair);
        uint256 supplyBefore = est.totalSupply();
        (uint112 r0Before, uint112 r1Before,) = IPairLike(pair).getReserves();

        vm.expectRevert(bytes("SafeMath: subtraction overflow"));
        Attacker(payable(attacker)).start(20_000 ether);
        vm.stopPrank();

        (uint112 r0After, uint112 r1After,) = IPairLike(pair).getReserves();
        emit log_named_decimal_uint("patched: pool WBNB before", poolWbnbBefore, 18);
        emit log_named_decimal_uint("patched: pool WBNB after", wbnb.balanceOf(pair), 18);
        emit log_named_decimal_uint("patched: attacker WBNB", wbnb.balanceOf(attacker), 18);
        assertEq(wbnb.balanceOf(attacker), 0, "attacker gains nothing");
        assertEq(wbnb.balanceOf(pair), poolWbnbBefore, "pool keeps its WBNB");
        assertEq(est.balanceOf(pair), poolEstBefore, "pool keeps its EST");
        assertEq(r0After, r0Before, "reserve0 unchanged");
        assertEq(r1After, r1Before, "reserve1 unchanged");
        assertEq(est.totalSupply(), supplyBefore, "no EST burned");
    }

    /// Sells 500,000 EST through the router, then makes one ordinary 100,000-EST transfer and
    /// returns how much EST that transfer removed from the pair (and from the total supply).
    function _sellThenTransfer() internal returns (uint256 wbnbOut, uint256 pairEstRemoved, uint256 supplyBurned) {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(EST, alice, 1_000_000 ether);

        address[] memory path = new address[](2);
        path[0] = EST;
        path[1] = WBNB_ADDR;
        vm.startPrank(alice);
        est.approve(PANCAKE_ROUTER_2, type(uint256).max);
        IRouterLike(PANCAKE_ROUTER_2).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            500_000 ether, 0, path, alice, block.timestamp
        );
        wbnbOut = wbnb.balanceOf(alice);

        uint256 pairEstBefore = est.balanceOf(pair);
        uint256 supplyBefore = est.totalSupply();
        est.transfer(bob, 100_000 ether);
        vm.stopPrank();
        pairEstRemoved = pairEstBefore - est.balanceOf(pair);
        supplyBurned = supplyBefore - est.totalSupply();
        assertEq(est.balanceOf(bob), 95_000 ether, "bob receives the amount minus the 5% fee");
    }

    /// Control: on the original code the transfer after a sell burns the sold EST out of the pair.
    function test_vulnerable_transferAfterSellBurnsFromPair() public {
        (, uint256 removed, uint256 burned) = _sellThenTransfer();
        emit log_named_decimal_uint("vulnerable: EST burned out of the pair by a plain transfer", removed, 18);
        assertEq(removed, 475_000 ether, "the 475,000 EST that entered the pair are burned from it");
        assertEq(burned, removed, "and removed from the supply");
    }

    /// Patched: a normal sell still pays out WBNB, and the next ordinary transfer no longer burns
    /// EST out of the pair (the pair's EST balance and reserves are untouched by it).
    function test_patched_sellThenTransferLeavesPairIntact() public {
        _applyPatch();
        (uint256 got, uint256 removed, uint256 burned) = _sellThenTransfer();
        emit log_named_decimal_uint("patched: alice sold 500,000 EST for WBNB", got, 18);
        emit log_named_decimal_uint("patched: EST removed from the pair by the next transfer", removed, 18);
        assertGt(got, 0, "sell pays out WBNB");
        assertEq(removed, 0, "no EST taken from the pair");
        assertEq(burned, 0, "nothing burned");
    }

    /// Patched: BNBDeposit.deposit() (which buys EST and adds EST/WBNB liquidity) still works.
    function test_patched_depositStillAddsLiquidity() public {
        _applyPatch();
        address carol = makeAddr("carol");
        uint256 amount = IBNBDepositLike(bnbDeposit).maxDeposit();
        vm.deal(carol, amount);
        uint256 totalLPBefore = IBNBDepositLike(bnbDeposit).totalLP();
        vm.prank(carol);
        IBNBDepositLike(bnbDeposit).deposit{value: amount}();
        uint256 minted = IBNBDepositLike(bnbDeposit).totalLP() - totalLPBefore;
        emit log_named_decimal_uint("patched: LP credited for one deposit", minted, 18);
        assertGt(minted, 0, "deposit adds liquidity and credits LP");
    }
}
