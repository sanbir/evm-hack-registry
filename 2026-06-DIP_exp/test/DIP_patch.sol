// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

// The PoC's own attack contract (DipExploit) and constants, reused unchanged.
import "./DIP_exp.sol";

// Patch verification for the DIP exploit (BSC, June 2026).
//
// The fix (patch/fix.diff): in DIP._transfer() the `isRouter` branch now returns after its
// super._transfer(). Before, it fell through to the same call at the end of the function, so
// every transfer from or to the Pancake router moved `amount` twice (SlowMist: missing return).
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/flatten/nexus_dip.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the
// same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-06-DIP_exp --match-path test/DIP_patch.sol -vv

interface IPancakePairView {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}

contract DIPPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x6c60bf5db0670ae94489d3dde2c60f271625db50.hex";

    IERC20 constant usdc = IERC20(USDC);
    IERC20 constant aic = IERC20(AIC);
    IERC20 constant dip = IERC20(DIP);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 104_598_278);
        vm.label(DIP, "DIP");
        vm.label(AIC, "AIC");
        vm.label(USDC, "USDC");
        vm.label(PANCAKE_ROUTER, "Pancake Router");
        vm.label(AIC_NEX_PAIR, "AIC/NEX Pair");
        vm.label(AIC_DIP_PAIR, "AIC/DIP Pair");
    }

    function _applyPatch() internal {
        vm.etch(DIP, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // anvil_state.json already holds code at this test contract's first CREATE address (the
    // helper the original run deployed), so `new DipExploit(...)` hits CreateCollision.
    // Deploy the same contract with CREATE2 and a fixed salt instead.
    function _deployExploit() internal returns (DipExploit) {
        return new DipExploit{salt: bytes32(uint256(0xD1B))}(ATTACKER);
    }

    function _pairReserves() internal view returns (uint256 aicReserve, uint256 dipReserve) {
        (uint112 r0, uint112 r1,) = IPancakePairView(AIC_DIP_PAIR).getReserves();
        (aicReserve, dipReserve) = (r0, r1); // token0 = AIC, token1 = DIP
    }

    /// Control: on the original DIP the attack collapses the pair's DIP reserve and profits.
    function test_vulnerable_exploitDrainsPair() public {
        (uint256 aicBefore,) = _pairReserves();
        DipExploit exploit = _deployExploit();
        uint256 usdcBefore = usdc.balanceOf(ATTACKER);
        vm.prank(ATTACKER);
        exploit.execute();
        uint256 profit = usdc.balanceOf(ATTACKER) - usdcBefore;
        (uint256 aicAfter, uint256 dipAfter) = _pairReserves();
        emit log_named_decimal_uint("vulnerable: attacker USDC profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: AIC/DIP pair AIC reserve before", aicBefore, 18);
        emit log_named_uint("vulnerable: AIC/DIP pair AIC reserve after (wei)", aicAfter);
        emit log_named_decimal_uint("vulnerable: AIC/DIP pair DIP reserve after", dipAfter, 18);
        assertGt(profit, 100_000 ether, "vulnerable DIP should be exploitable");
        assertLt(aicAfter, 1 ether, "AIC side drained");
    }

    /// The patched DIP: skim(router) moves the surplus once, the DIP reserve never collapses,
    /// the attacker cannot repay the flash swap and the whole transaction reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 aicBefore, uint256 dipBefore) = _pairReserves();
        uint256 usdcBefore = usdc.balanceOf(ATTACKER);
        DipExploit exploit = _deployExploit();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("ERC20: transfer amount exceeds balance"));
        exploit.execute();

        (uint256 aicAfter, uint256 dipAfter) = _pairReserves();
        emit log_named_decimal_uint("patched: AIC/DIP pair AIC reserve", aicAfter, 18);
        emit log_named_decimal_uint("patched: AIC/DIP pair DIP reserve", dipAfter, 18);
        assertEq(aicAfter, aicBefore, "pair keeps its AIC");
        assertEq(dipAfter, dipBefore, "pair keeps its DIP");
        assertEq(usdc.balanceOf(ATTACKER), usdcBefore, "attacker gains no USDC");
    }

    /// The attack's middle step in isolation, on the patched DIP: a taxed direct transfer, then
    /// skim(router) takes only the real surplus and sync() leaves the DIP reserve where it was.
    function test_patched_skimMovesSurplusOnce() public {
        _applyPatch();
        address user = makeAddr("dipHolder");
        (, uint256 dipReserve) = _pairReserves();
        deal(DIP, user, 1_000_000 ether);

        uint256 routerBefore = dip.balanceOf(PANCAKE_ROUTER);
        // A direct transfer into the pair is a taxed sell: 6% to feeAddress, 94% lands.
        vm.prank(user);
        dip.transfer(AIC_DIP_PAIR, 1_000_000 ether);
        uint256 landed = dip.balanceOf(AIC_DIP_PAIR) - dipReserve;
        assertEq(landed, 940_000 ether, "94% lands in the pair");

        IPancakePair(AIC_DIP_PAIR).skim(PANCAKE_ROUTER);
        assertEq(dip.balanceOf(PANCAKE_ROUTER) - routerBefore, landed, "router receives the surplus once");
        assertEq(dip.balanceOf(AIC_DIP_PAIR), dipReserve, "pair balance back to its reserve, not below");

        IPancakePair(AIC_DIP_PAIR).sync();
        (, uint256 dipAfter) = _pairReserves();
        assertEq(dipAfter, dipReserve, "sync leaves the DIP reserve unchanged");
    }

    /// Honest trading still works on the patched DIP: a router buy pays the user, a router sell
    /// is taxed 6% as designed, and a plain transfer to the router moves the amount exactly once.
    function test_patched_routerTradingStillWorks() public {
        _applyPatch();
        address user = makeAddr("trader");
        deal(AIC, user, 10_000 ether);
        address[] memory path = new address[](2);

        // Buy DIP with AIC through the router.
        path[0] = AIC;
        path[1] = DIP;
        vm.startPrank(user);
        aic.approve(PANCAKE_ROUTER, type(uint256).max);
        IPancakeRouter(PANCAKE_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            10_000 ether, 0, path, user, block.timestamp
        );
        uint256 bought = dip.balanceOf(user);
        assertGt(bought, 0, "buy delivers DIP");

        // Sell half back: the pair receives 94%, 6% goes to the fee address.
        uint256 sellAmt = bought / 2;
        (, uint256 dipReserve) = _pairReserves();
        dip.approve(PANCAKE_ROUTER, type(uint256).max);
        path[0] = DIP;
        path[1] = AIC;
        IPancakeRouter(PANCAKE_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            sellAmt, 0, path, user, block.timestamp
        );
        (, uint256 dipReserveAfter) = _pairReserves();
        assertEq(dipReserveAfter - dipReserve, sellAmt - (sellAmt * 6) / 100, "sell is taxed 6%");
        assertGt(aic.balanceOf(user), 0, "sell delivers AIC");

        // A transfer to the router debits the sender exactly once.
        uint256 left = dip.balanceOf(user);
        uint256 routerBefore = dip.balanceOf(PANCAKE_ROUTER);
        dip.transfer(PANCAKE_ROUTER, left);
        vm.stopPrank();
        assertEq(dip.balanceOf(user), 0, "sender debited exactly the amount");
        assertEq(dip.balanceOf(PANCAKE_ROUTER) - routerBefore, left, "router credited exactly the amount");
    }
}
