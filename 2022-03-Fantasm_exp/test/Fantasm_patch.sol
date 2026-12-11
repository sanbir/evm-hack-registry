// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Fantasm Finance Pool exploit (Fantom, Mar 2022).
//
// The fix (patch/fix.diff): Pool.mint() keeps the `_minFtmIn` that calcMint() returns and
// requires `msg.value` to cover it:
//
//     require(_minFtmIn <= _ftmIn, "Pool::mint: Not enough FTM input");
//
// calcMint(0, fsm) prices the full xFTM amount (FSM value / (1 - CR)) and returns the FTM
// collateral that must back it, but the original mint() discarded that return value, so an
// FSM-only mint was credited as if the FTM leg had been paid.
//
// The Pool has no verified source in the Playground bundle. Its source is the protocol's own
// repository (FantasmFinance/fantasm-contracts @ 38d243b5, contracts/Pool.sol);
// patch/build-runtime.sh checks that this source compiles to the deployed code and writes the
// patched runtime patch/runtime/<pool>.hex, which this test etches over the Pool.
//
// Run offline: _shared/run_poc.sh 2022-03-Fantasm_exp --match-path test/Fantasm_patch.sol -vv

interface IFantasmPool {
    function calcMint(uint256 _ftmIn, uint256 _fantasmIn)
        external
        view
        returns (uint256 _xftmOut, uint256 _minFtmIn, uint256 _minFantasmIn, uint256 _fee);
    function mint(uint256 _fantasmIn, uint256 _minXftmOut) external payable;
    function collect() external;
    function collateralRatio() external view returns (uint256);
    function feeReserve() external view returns (address);
    function mintingFee() external view returns (uint256);
}

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

IFantasmPool constant POOL = IFantasmPool(0x880672AB1d46D987E5d663Fc7476CD8df3C9f937);
IToken constant FSM = IToken(0xaa621D2002b5a6275EF62d7a065A865167914801);
IToken constant XFTM = IToken(0xfBD2945D3601f21540DDD85c29C5C3CaF108B96F);
IToken constant WFTM = IToken(0x21be370D5312f44cB42ce377BC9b8a0cEF1A4C83);
address constant FSM_HOLDER = 0x9362e8cF30635de48Bdf8DA52139EEd8f1e5d400;

contract FantasmPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x880672ab1d46d987e5d663fc7476cd8df3c9f937.hex";
    uint256 constant FSM_IN = 100 ether;
    uint256 constant STOLEN = 27_808_380_491_957_617_661_247; // xFTM minted in the original PoC

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8552", 32_971_742);
        vm.label(address(POOL), "Fantasm Pool");
        vm.label(address(FSM), "FSM");
        vm.label(address(XFTM), "xFTM");
        vm.label(address(WFTM), "WFTM");
    }

    function _applyPatch() internal {
        vm.etch(address(POOL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Steps 1-2 of test/Fantasm_exp.sol: take 100 FSM from the holder and approve the pool.
    function _fund() internal {
        vm.prank(FSM_HOLDER);
        FSM.transfer(address(this), FSM_IN);
        FSM.approve(address(POOL), type(uint256).max);
    }

    /// Control: on the original Pool an FSM-only mint (0 FTM) is credited the full,
    /// FTM-backed xFTM amount, and collect() mints it.
    function test_vulnerable_fsmOnlyMintIssuesUnbackedXftm() public {
        _fund();
        (uint256 quoted, uint256 minFtmIn,,) = POOL.calcMint(0, FSM_IN);
        emit log_named_decimal_uint("collateral ratio (1e6 = 100%)", POOL.collateralRatio(), 4);
        emit log_named_decimal_uint("calcMint(0, 100 FSM): xFTM out", quoted, 18);
        emit log_named_decimal_uint("calcMint(0, 100 FSM): FTM required", minFtmIn, 18);
        uint256 poolWftmBefore = WFTM.balanceOf(address(POOL));

        POOL.mint(FSM_IN, 1); // msg.value == 0
        vm.roll(32_971_743);
        POOL.collect();

        emit log_named_decimal_uint("vulnerable: attacker xFTM", XFTM.balanceOf(address(this)), 18);
        emit log_named_decimal_uint("vulnerable: reserve WFTM paid out as fee", poolWftmBefore - WFTM.balanceOf(address(POOL)), 18);
        assertEq(XFTM.balanceOf(address(this)), STOLEN, "full FTM-backed amount minted");
        assertEq(quoted, STOLEN);
        assertGt(minFtmIn, 27_000 ether, "about 27k FTM of collateral was owed");
        assertEq(FSM.balanceOf(address(this)), 0, "only the 100 FSM were paid");
        assertLt(WFTM.balanceOf(address(POOL)), poolWftmBefore, "no FTM came in; the fee even left the reserve");
    }

    /// Patched: the same FSM-only mint reverts; nothing is credited or minted and the FSM stays.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        _fund();
        uint256 xftmSupply = XFTM.totalSupply();
        uint256 fsmSupply = FSM.totalSupply();
        uint256 poolWftm = WFTM.balanceOf(address(POOL));

        vm.expectRevert(bytes("Pool::mint: Not enough FTM input"));
        POOL.mint(FSM_IN, 1);
        vm.roll(32_971_743);
        POOL.collect(); // nothing pending: mints nothing

        emit log_named_decimal_uint("patched: attacker xFTM", XFTM.balanceOf(address(this)), 18);
        assertEq(XFTM.balanceOf(address(this)), 0, "no xFTM for the attacker");
        assertEq(XFTM.totalSupply(), xftmSupply, "xFTM supply unchanged");
        assertEq(FSM.balanceOf(address(this)), FSM_IN, "FSM not taken");
        assertEq(FSM.totalSupply(), fsmSupply, "no FSM burned");
        assertEq(WFTM.balanceOf(address(POOL)), poolWftm, "pool reserve unchanged");
    }

    /// Patched: an honest two-legged mint (FTM + the FSM share calcMint asks for) still works
    /// and pays out exactly the quoted xFTM; the FTM lands in the reserve and the FSM is burned.
    function test_patched_mintWithFtmAndFsmStillWorks() public {
        _applyPatch();
        _fund();
        uint256 ftmIn = 1_000 ether;
        (uint256 xftmOut, uint256 minFtmIn, uint256 minFsmIn, uint256 fee) = POOL.calcMint(ftmIn, 0);
        assertEq(minFtmIn, ftmIn);
        assertGt(minFsmIn, 0);
        assertLt(minFsmIn, FSM_IN);

        address feeReserve = POOL.feeReserve();
        uint256 poolWftm = WFTM.balanceOf(address(POOL));
        uint256 feeReserveWftm = WFTM.balanceOf(feeReserve);
        uint256 fsmSupply = FSM.totalSupply();
        vm.deal(address(this), ftmIn);

        POOL.mint{value: ftmIn}(FSM_IN, xftmOut);
        vm.roll(32_971_743);
        POOL.collect();

        emit log_named_decimal_uint("honest mint: FTM in", ftmIn, 18);
        emit log_named_decimal_uint("honest mint: FSM burned", minFsmIn, 18);
        emit log_named_decimal_uint("honest mint: xFTM out", XFTM.balanceOf(address(this)), 18);
        assertEq(XFTM.balanceOf(address(this)), xftmOut, "quoted xFTM minted");
        // xFTM = FTM / CR, less the fee: never more than the collateral supports
        assertEq(xftmOut, (ftmIn * 1e6 * (1e6 - POOL.mintingFee())) / POOL.collateralRatio() / 1e6);
        assertEq(FSM.balanceOf(address(this)), FSM_IN - minFsmIn, "only the required FSM taken");
        assertEq(FSM.totalSupply(), fsmSupply - minFsmIn, "FSM burned");
        assertEq(WFTM.balanceOf(address(POOL)), poolWftm + ftmIn - fee, "FTM collateral in the reserve");
        assertEq(WFTM.balanceOf(feeReserve), feeReserveWftm + fee, "fee paid");
    }
}
