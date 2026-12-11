// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.21;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {
    EtherFiVedaAtomicQueueExploit,
    IAtomicQueue,
    ATTACKER,
    QUEUE,
    LIQUID_ETH,
    USDC,
    FORK_BLOCK
} from "./EtherFiVedaAtomicQueue_exp.sol";

// Patch verification for the ether.fi Liquid / Veda AtomicQueue drain (Sep 2026).
//
// The fix (patch/fix.diff): solve() reverts with AtomicQueue__SolverNotCaller unless
// msg.sender == solver, so `want` can only be pulled from the address that started the
// solve. The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/...) compiled with the on-chain contract's exact compiler settings; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-09-EtherFiVedaAtomicQueue_exp --match-path test/EtherFiVedaAtomicQueue_patch.sol -vv

/// A minimal honest solver in the style of Veda's AtomicSolverV3: it calls solve() with
/// its own address and, in finishSolve, approves the queue for the `want` it owes.
contract HonestSolver {
    function run(address offer, address want, address[] calldata users) external {
        IAtomicQueue(QUEUE).solve(offer, want, users, "", address(this));
    }

    function finishSolve(bytes calldata, address initiator, address, address want, uint256, uint256 assetsForWant)
        external
    {
        require(msg.sender == QUEUE, "not queue");
        require(initiator == address(this), "wrong initiator");
        IERC20(want).approve(QUEUE, assetsForWant);
    }
}

contract EtherFiVedaAtomicQueuePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xd45884b592e316eb816199615a95c182f75dea07.hex";

    address[9] liquidVictims = [
        0x69da29127BC31909c26080105B585345DDe847D4,
        0x1226C76300A2a611182c08614B260c88bd6DB3B1,
        0xeE8D39AB46C685889B3E4A31347deDB5739D553D,
        0x0EACbaA94AEcc4e51d299a99915F64EE96F3b468,
        0x13B90df23158808185B247aB61EDe61b75d49E23,
        0x0ec7E8C2DDdEC157589208D19feF4927607CCfD1,
        0x516E726f53576Ee00Db9B96291CDD0F7EB5F8Cc7,
        0x4D4Ef453CF782926825F5768499C7e02DaA3A9E7,
        0x2cFb075E8FC0D99837653629B0A3d527f0769a1A
    ];
    address[2] usdcVictims = [0x047e7CFA2702f95DE867A86a74CaF60E2DdBFF72, 0xEaBf4c3eA4bDef8A1eEf812296023D866D6E0F1A];

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(QUEUE, "AtomicQueue");
        vm.label(LIQUID_ETH, "liquidETH");
        vm.label(USDC, "USDC");
        // Same as the PoC: the live victims' wallets did not revert on finishSolve.
        for (uint256 i; i < liquidVictims.length; ++i) vm.etch(liquidVictims[i], hex"00");
        for (uint256 i; i < usdcVictims.length; ++i) vm.etch(usdcVictims[i], hex"00");
    }

    function _applyPatch() internal {
        vm.etch(QUEUE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _victimLiquidEth() internal view returns (uint256 total) {
        for (uint256 i; i < liquidVictims.length; ++i) total += IERC20(LIQUID_ETH).balanceOf(liquidVictims[i]);
    }

    function _victimUsdc() internal view returns (uint256 total) {
        for (uint256 i; i < usdcVictims.length; ++i) total += IERC20(USDC).balanceOf(usdcVictims[i]);
    }

    /// Control: the original queue lets the exploit drain all 11 approvers.
    function test_vulnerable_drainsApprovers() public {
        uint256 liqBefore = _victimLiquidEth();
        uint256 usdcBefore = _victimUsdc();
        EtherFiVedaAtomicQueueExploit exploit = new EtherFiVedaAtomicQueueExploit(ATTACKER);
        vm.prank(ATTACKER);
        exploit.attack();

        uint256 liqProfit = IERC20(LIQUID_ETH).balanceOf(ATTACKER);
        uint256 usdcProfit = IERC20(USDC).balanceOf(ATTACKER);
        emit log_named_decimal_uint("vulnerable: attacker liquidETH", liqProfit, 18);
        emit log_named_decimal_uint("vulnerable: attacker USDC", usdcProfit, 6);
        emit log_named_decimal_uint("vulnerable: approvers lost liquidETH", liqBefore - _victimLiquidEth(), 18);
        emit log_named_decimal_uint("vulnerable: approvers lost USDC", usdcBefore - _victimUsdc(), 6);
        assertGt(liqProfit, 14 ether, "liquidETH drained");
        assertGt(usdcProfit, 7e6, "USDC drained");
        assertEq(liqBefore - _victimLiquidEth(), liqProfit, "victims lost what the attacker gained");
    }

    /// The patched queue: the same attack reverts on its first solve() and nobody loses anything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 liqBefore = _victimLiquidEth();
        uint256 usdcBefore = _victimUsdc();
        uint256 allowanceBefore = IERC20(LIQUID_ETH).allowance(liquidVictims[0], QUEUE);

        EtherFiVedaAtomicQueueExploit exploit = new EtherFiVedaAtomicQueueExploit(ATTACKER);
        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSignature("AtomicQueue__SolverNotCaller(address)", liquidVictims[0]));
        exploit.attack();

        emit log_named_decimal_uint("patched: attacker liquidETH", IERC20(LIQUID_ETH).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: approvers' liquidETH (unchanged)", _victimLiquidEth(), 18);
        emit log_named_decimal_uint("patched: approvers' USDC (unchanged)", _victimUsdc(), 6);
        assertEq(IERC20(LIQUID_ETH).balanceOf(ATTACKER), 0, "attacker gets no liquidETH");
        assertEq(IERC20(USDC).balanceOf(ATTACKER), 0, "attacker gets no USDC");
        assertEq(_victimLiquidEth(), liqBefore, "approvers keep their liquidETH");
        assertEq(_victimUsdc(), usdcBefore, "approvers keep their USDC");
        assertEq(IERC20(LIQUID_ETH).allowance(liquidVictims[0], QUEUE), allowanceBefore, "allowance not spent");
    }

    /// The patched queue still serves its purpose: a user's liquidETH -> USDC request is
    /// filled by a solver that calls solve() itself and pays the agreed price.
    function test_patched_solverStillFillsRequests() public {
        _applyPatch();
        address user = makeAddr("user");
        HonestSolver solver = new HonestSolver();
        deal(LIQUID_ETH, user, 2 ether);
        deal(USDC, address(solver), 10_000e6);

        // 1 liquidETH at 2,500 USDC each (atomicPrice is in want decimals per 1e18 offer).
        vm.startPrank(user);
        IERC20(LIQUID_ETH).approve(QUEUE, type(uint256).max);
        IAtomicQueue(QUEUE).updateAtomicRequest(
            LIQUID_ETH,
            USDC,
            IAtomicQueue.AtomicRequest({
                deadline: uint64(block.timestamp + 1 days), atomicPrice: 2_500e6, offerAmount: 1 ether, inSolve: false
            })
        );
        vm.stopPrank();

        address[] memory users = new address[](1);
        users[0] = user;

        // Anyone else naming this solver is refused...
        vm.expectRevert(abi.encodeWithSignature("AtomicQueue__SolverNotCaller(address)", address(solver)));
        IAtomicQueue(QUEUE).solve(LIQUID_ETH, USDC, users, "", address(solver));

        // ...the solver itself fills the request.
        solver.run(LIQUID_ETH, USDC, users);
        emit log_named_decimal_uint("patched: user USDC received", IERC20(USDC).balanceOf(user), 6);
        assertEq(IERC20(USDC).balanceOf(user), 2_500e6, "user paid at the requested price");
        assertEq(IERC20(LIQUID_ETH).balanceOf(user), 1 ether, "user sold exactly offerAmount");
        assertEq(IERC20(LIQUID_ETH).balanceOf(address(solver)), 1 ether, "solver received the offer");
        assertEq(IERC20(USDC).balanceOf(address(solver)), 7_500e6, "solver paid want");
    }
}
