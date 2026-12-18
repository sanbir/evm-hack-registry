// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import "../interface.sol";
// The EVM Playground's copy of the DeFiHackLabs attack (contract `vETH`): the same calls
// as test/vETH_exp.sol, keeping its profit in the exploit contract.
import {vETH as VETHExploit} from "./2024-11-vETH.sol";

// Patch verification for the vETH (Lambo.win, Nov 2024) virtual-liquidity exploit.
//
// The fix (patch/fix.diff): VirtualToken.takeLoan() requires the recipient pool's LP
// totalSupply() to be 0, so unbacked virtual vETH can only seed a brand-new pool (the
// launch flow), never a live pool. The patched runtime in patch/runtime/<address>.hex is
// the patched source (patch/src/...) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2024-11-vETH_exp --match-path test/vETH_patch.sol -vv

interface IVirtualToken {
    function takeLoan(address to, uint256 amount) external payable;
    function getLoanDebt(address user) external view returns (uint256);
    function addToWhiteList(address user) external;
    function owner() external view returns (address);
    function cashIn() external payable;
    function cashOut(uint256 amount) external returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

interface IPairMint {
    function mint(address to) external returns (uint256 liquidity);
}

/// A plain token for the honest-launch test.
contract LaunchToken {
    string public constant name = "Launch";
    string public constant symbol = "LNCH";
    uint8 public constant decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(uint256 supply) {
        totalSupply = supply;
        balanceOf[msg.sender] = supply;
    }

    function transfer(address to, uint256 v) external returns (bool) {
        balanceOf[msg.sender] -= v;
        balanceOf[to] += v;
        return true;
    }

    function approve(address s, uint256 v) external returns (bool) {
        allowance[msg.sender][s] = v;
        return true;
    }

    function transferFrom(address f, address to, uint256 v) external returns (bool) {
        allowance[f][msg.sender] -= v;
        balanceOf[f] -= v;
        balanceOf[to] += v;
        return true;
    }
}

contract VETHPatchTest is Test {
    uint256 constant FORK_BLOCK = 21_184_778 - 1; // same block as test/vETH_exp.sol
    string constant PATCHED_RUNTIME = "patch/runtime/0x280a8955a11fcd81d72ba1f99d265a48ce39ac2e.hex";

    IVirtualToken constant VETH = IVirtualToken(0x280A8955A11FcD81D72bA1F99d265A48ce39aC2E);
    IUniswapV2Pair constant PAIR = IUniswapV2Pair(0x0634866dfd8F05019c2A6e1773dC64Cb5a5D3E6c);
    IUniswapV2Factory constant UNI_FACTORY = IUniswapV2Factory(0x5C69bEe701ef814a2B6a3EDD4B1652CB9cc5aA6f);
    address constant LAMBO_FACTORY = 0x62f250CF7021e1CF76C765deC8EC623FE173a1b5;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(address(VETH), "vETH");
        vm.label(address(PAIR), "Uniswap V2: vETH-BIF");
        vm.label(LAMBO_FACTORY, "LamboFactory");
    }

    function _applyPatch() internal {
        vm.etch(address(VETH), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _pairVeth() internal view returns (uint256 r0) {
        (r0,,) = PAIR.getReserves(); // token0 = vETH
    }

    /// Control: the unpatched token lets the factory mint 300 unbacked vETH into the live
    /// pool and the attacker walks out with the pool's real vETH as ETH.
    function test_vulnerable_poolDrained() public {
        uint256 reserveBefore = _pairVeth();
        uint256 debtBefore = VETH.getLoanDebt(address(PAIR));
        VETHExploit exploit = new VETHExploit();
        exploit.testExploit();

        uint256 reserveAfter = _pairVeth();
        uint256 debtAfter = VETH.getLoanDebt(address(PAIR));
        emit log_named_decimal_uint("vulnerable: exploit profit (ETH)", address(exploit).balance, 18);
        emit log_named_decimal_uint("vulnerable: pair vETH reserve before", reserveBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair vETH reserve after", reserveAfter, 18);
        emit log_named_decimal_uint("vulnerable: pair vETH debt before", debtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair vETH debt after", debtAfter, 18);
        // Real (non-virtual) vETH left in the pool: reserve minus the virtual debt.
        emit log_named_decimal_uint("vulnerable: real vETH in pair after", reserveAfter - debtAfter, 18);

        assertEq(address(exploit).balance, 132_513_467_878_004_258_374, "attacker nets 132.51 ETH");
        assertEq(debtAfter, debtBefore + 300 ether, "300 virtual vETH lent into the live pool");
        assertLt(reserveAfter - debtAfter, reserveBefore - debtBefore, "pool's real vETH drained");
    }

    /// The patched token: the same attack reverts and the pool keeps its vETH.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 reserveBefore = _pairVeth();
        uint256 pairBalBefore = VETH.balanceOf(address(PAIR));
        uint256 debtBefore = VETH.getLoanDebt(address(PAIR));
        uint256 supplyBefore = VETH.totalSupply();

        VETHExploit exploit = new VETHExploit();
        // takeLoan reverts inside the factory call (swallowed by the exploit's low-level
        // call); the sell-back into the real reserves returns less ETH than was borrowed,
        // so WETH.deposit{value: borrowed} fails and the whole flash loan reverts.
        vm.expectRevert(bytes(""));
        exploit.testExploit();

        assertEq(address(exploit).balance, 0, "no profit");
        assertEq(_pairVeth(), reserveBefore, "pair reserve unchanged");
        assertEq(VETH.balanceOf(address(PAIR)), pairBalBefore, "pair vETH unchanged");
        assertEq(VETH.getLoanDebt(address(PAIR)), debtBefore, "no loan into the live pool");
        assertEq(VETH.totalSupply(), supplyBefore, "no unbacked vETH minted");
        emit log_named_decimal_uint("patched: pair vETH reserve (unchanged)", reserveBefore, 18);
    }

    /// The factory itself can no longer lend into a pool that already has liquidity.
    function test_patched_loanIntoLivePoolReverts() public {
        _applyPatch();
        vm.prank(LAMBO_FACTORY);
        vm.expectRevert(bytes("Virtual liquidity only seeds a new pool"));
        VETH.takeLoan(address(PAIR), 300 ether);
    }

    /// The launch flow still works: virtual vETH seeds a brand-new pool, traders buy and
    /// sell against it, and the virtual vETH never leaves the pool.
    function test_patched_launchIntoNewPoolStillWorks() public {
        _applyPatch();
        LaunchToken token = new LaunchToken(1_000_000_000 ether);

        // createLaunchPad: new pair, virtual loan into it, token supply into it, LP burned.
        address pool = UNI_FACTORY.createPair(address(VETH), address(token));
        vm.prank(LAMBO_FACTORY);
        VETH.takeLoan(pool, 300 ether);
        token.transfer(pool, 1_000_000_000 ether);
        IPairMint(pool).mint(address(0));
        assertEq(VETH.getLoanDebt(pool), 300 ether, "virtual debt recorded on the new pool");
        assertEq(VETH.balanceOf(pool), 300 ether, "pool seeded with 300 virtual vETH");

        // A second loan into the now-live pool is refused (next block, so the per-block cap
        // is not what stops it).
        vm.roll(block.number + 1);
        vm.prank(LAMBO_FACTORY);
        vm.expectRevert(bytes("Virtual liquidity only seeds a new pool"));
        VETH.takeLoan(pool, 1 ether);

        // An honest trader: cash in 1 ETH, buy tokens, sell them back, cash out.
        address alice = makeAddr("alice");
        vm.prank(VETH.owner());
        VETH.addToWhiteList(alice);
        vm.deal(alice, 1 ether);
        vm.startPrank(alice);
        VETH.cashIn{value: 1 ether}();
        bool vethIsToken0 = IUniswapV2Pair(pool).token0() == address(VETH);
        (uint256 rA, uint256 rB,) = IUniswapV2Pair(pool).getReserves();
        (uint256 rV, uint256 rT) = vethIsToken0 ? (rA, rB) : (rB, rA);
        uint256 out = (1 ether * 997 * rT) / (rV * 1000 + 1 ether * 997);
        VETH.transfer(pool, 1 ether);
        IUniswapV2Pair(pool).swap(vethIsToken0 ? 0 : out, vethIsToken0 ? out : 0, alice, "");
        assertEq(token.balanceOf(alice), out, "alice bought tokens");

        (rA, rB,) = IUniswapV2Pair(pool).getReserves();
        (rV, rT) = vethIsToken0 ? (rA, rB) : (rB, rA);
        uint256 back = (out * 997 * rV) / (rT * 1000 + out * 997);
        token.transfer(pool, out);
        IUniswapV2Pair(pool).swap(vethIsToken0 ? back : 0, vethIsToken0 ? 0 : back, alice, "");
        uint256 eth = VETH.cashOut(back);
        vm.stopPrank();

        emit log_named_decimal_uint("patched launch: alice round-trip ETH back", eth, 18);
        assertGt(eth, 0.98 ether, "round trip returns ~1 ETH minus fees");
        assertLe(eth, 1 ether, "no more than she put in");
        assertGe(VETH.balanceOf(pool), 300 ether, "virtual vETH stays in the pool");
    }
}
