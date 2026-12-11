// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {Attack} from "./2022-05-FortressLoans.sol";

// Patch verification for the Fortress Loans exploit (BSC, May 2022).
//
// The fix (patch/fix.diff) is Umbrella's own commit b771082 ("fix: count signatures"):
// Chain.submit() counts only signatures from signers with a non-zero StakingBank balance
// toward requiredSignatures, instead of the loop index (every signature supplied). The
// patched runtime in patch/runtime/<address>.hex is the patched Chain source compiled with
// the on-chain contract's exact settings (solc 0.6.8, no optimizer), immutables carried
// over; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code
// the EVM Playground runs in "Patched" mode.
//
// The attack is the Playground's exploit contract (test/2022-05-FortressLoans.sol): at the
// attack block Proposal 11 is already queued, so one exploit() call executes it, poisons
// FTS-USD / MAHA-USD through Chain.submit(), borrows the cash of all 13 markets and swaps
// the loot to USDT for msg.sender. The original test/FortressLoans_exp.sol forks several
// earlier blocks that the offline anvil_state.json does not contain.
//
// Run offline: _shared/run_poc.sh 2022-05-FortressLoans_exp --match-path test/FortressLoans_patch.sol -vv

interface IChainP {
    function submit(uint32, bytes32, bytes32[] memory, uint256[] memory, uint8[] memory, bytes32[] memory, bytes32[] memory)
        external;
    function getCurrentValue(bytes32 key) external view returns (uint256 value, uint256 timestamp);
    function getLatestBlockId() external view returns (uint32);
    function requiredSignatures() external view returns (uint16);
    function stakingBank() external view returns (address);
}

interface IOracleP {
    function getUnderlyingPrice(address fToken) external view returns (uint256);
}

interface IUnitrollerP {
    function getAllMarkets() external view returns (address[] memory);
}

interface IFTokenP {
    function getCash() external view returns (uint256);
}

interface IERC20P {
    function balanceOf(address) external view returns (uint256);
}

contract FortressLoansPatchTest is Test {
    address constant CHAIN = 0xc11B687cd6061A6516E23769E4657b6EfA25d78E; // Umbrella Chain (patched)
    address constant ORACLE = 0x00fcF33BFa9e3fF791b2b819Ab2446861a318285; // FortressPriceOracle
    address constant UNITROLLER = 0x67340Bd16ee5649A37015138B3393Eb5ad17c195;
    address constant FTS = 0x4437743ac02957068995c48E08465E0EE1769fBE;
    address constant FFTS = 0x854C266b06445794FA543b1d8f6137c35924C9EB;
    address constant MAHA = 0xCE86F7fcD3B40791F63B86C3ea3B8B355Ce2685b;
    address constant USDT = 0x55d398326f99059fF775485246999027B3197955;
    bytes32 constant FTS_USD = 0x000000000000000000000000000000000000000000000000004654532d555344;
    string constant PATCHED_RUNTIME = "patch/runtime/0xc11b687cd6061a6516e23769e4657b6efa25d78e.hex";

    address attacker = makeAddr("attacker");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 17_634_663);
        vm.label(CHAIN, "Chain");
        vm.label(ORACLE, "FortressPriceOracle");
        vm.label(UNITROLLER, "Unitroller");
    }

    function _applyPatch() internal {
        vm.etch(CHAIN, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The 13 markets the exploit borrows from (same indices as the exploit contract).
    function _markets() internal view returns (address[13] memory m) {
        address[] memory all = IUnitrollerP(UNITROLLER).getAllMarkets();
        for (uint256 i; i < 12; i++) {
            m[i] = all[i];
        }
        m[12] = all[14];
    }

    function _cashes() internal view returns (uint256[13] memory c) {
        address[13] memory m = _markets();
        for (uint256 i; i < 13; i++) {
            c[i] = IFTokenP(m[i]).getCash();
        }
    }

    /// Deploy the exploit and fund it like the Playground / the original PoC do:
    /// 100 FTS for the fFTS mint and 3.0203 MAHA for the trove leg.
    function _deployAttack() internal returns (Attack a) {
        vm.prank(attacker);
        a = new Attack();
        deal(FTS, address(a), 100 ether);
        deal(MAHA, address(a), 3_020_309_536_199_074_866);
    }

    /// Control: on the original Chain the forged submit() is accepted, FTS is priced at 4e34
    /// and every market is drained; the attacker ends with ~3.01M USDT.
    function test_vulnerable_forgedPriceDrainsMarkets() public {
        uint256[13] memory before = _cashes();
        Attack a = _deployAttack();
        vm.prank(attacker);
        a.exploit();

        uint256 usdt = IERC20P(USDT).balanceOf(attacker);
        (uint256 price,) = IChainP(CHAIN).getCurrentValue(FTS_USD);
        emit log_named_decimal_uint("vulnerable: attacker USDT", usdt, 18);
        emit log_named_uint("vulnerable: FTS-USD in Chain", price);
        assertEq(price, 4e34, "FTS-USD poisoned");
        assertGt(usdt, 3_000_000 ether, "attacker should net > 3M USDT");
        uint256[13] memory afterC = _cashes();
        for (uint256 i; i < 13; i++) {
            assertLt(afterC[i], before[i] / 1000 + 1, "market drained");
        }
    }

    /// Patched: the same exploit() reverts in Chain.submit() with "not enough signatures";
    /// the price feed, the markets' cash and the attacker's balance are unchanged.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[13] memory before = _cashes();
        (uint256 priceBefore, uint256 tsBefore) = IChainP(CHAIN).getCurrentValue(FTS_USD);
        uint256 oracleBefore = IOracleP(ORACLE).getUnderlyingPrice(FFTS);

        Attack a = _deployAttack();
        vm.prank(attacker);
        vm.expectRevert(bytes("not enough signatures"));
        a.exploit();

        (uint256 priceAfter, uint256 tsAfter) = IChainP(CHAIN).getCurrentValue(FTS_USD);
        emit log_named_uint("patched: FTS-USD in Chain", priceAfter);
        emit log_named_uint("patched: oracle price of fFTS", IOracleP(ORACLE).getUnderlyingPrice(FFTS));
        emit log_named_decimal_uint("patched: attacker USDT", IERC20P(USDT).balanceOf(attacker), 18);
        assertEq(priceAfter, priceBefore, "FTS-USD unchanged");
        assertEq(tsAfter, tsBefore, "FTS-USD timestamp unchanged");
        assertEq(IOracleP(ORACLE).getUnderlyingPrice(FFTS), oracleBefore, "oracle price unchanged");
        assertLt(priceAfter, 1e18, "FTS stays priced below 1 USD");
        assertEq(IERC20P(USDT).balanceOf(attacker), 0, "attacker gets nothing");
        uint256[13] memory afterC = _cashes();
        for (uint256 i; i < 13; i++) {
            assertEq(afterC[i], before[i], "market cash unchanged");
        }
    }

    // ---- honest submissions through the patched Chain ----

    function _signers(uint256 n) internal returns (address[] memory addrs, uint256[] memory pks) {
        addrs = new address[](n);
        pks = new uint256[](n);
        for (uint256 i; i < n; i++) {
            (addrs[i], pks[i]) = makeAddrAndKey(string(abi.encodePacked("validator", vm.toString(i))));
        }
        // submit() requires signers in strictly ascending address order
        for (uint256 i; i < n; i++) {
            for (uint256 j = i + 1; j < n; j++) {
                if (addrs[j] < addrs[i]) {
                    (addrs[i], addrs[j]) = (addrs[j], addrs[i]);
                    (pks[i], pks[j]) = (pks[j], pks[i]);
                }
            }
        }
    }

    function _submit(uint256[] memory pks, uint256 value) internal returns (uint32 ts) {
        ts = uint32(block.timestamp);
        bytes32 root = keccak256("honest root");
        bytes32[] memory keys = new bytes32[](1);
        keys[0] = FTS_USD;
        uint256[] memory values = new uint256[](1);
        values[0] = value;
        bytes32 affidavit = keccak256(abi.encodePacked(ts, root, keys[0], values[0]));
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", affidavit));
        uint8[] memory v = new uint8[](pks.length);
        bytes32[] memory r = new bytes32[](pks.length);
        bytes32[] memory s = new bytes32[](pks.length);
        for (uint256 i; i < pks.length; i++) {
            (v[i], r[i], s[i]) = vm.sign(pks[i], digest);
        }
        IChainP(CHAIN).submit(ts, root, keys, values, v, r, s);
    }

    /// requiredSignatures staked validators can still publish a new block and FCD value.
    function test_patched_stakedValidatorsCanSubmit() public {
        _applyPatch();
        uint256 n = IChainP(CHAIN).requiredSignatures();
        (address[] memory addrs, uint256[] memory pks) = _signers(n);
        address bank = IChainP(CHAIN).stakingBank();
        for (uint256 i; i < n; i++) {
            deal(bank, addrs[i], 1_000 ether);
        }
        uint32 blockBefore = IChainP(CHAIN).getLatestBlockId();

        uint32 ts = _submit(pks, 45_000_000_000_000_000); // an honest ~0.045 USD
        (uint256 value, uint256 stamp) = IChainP(CHAIN).getCurrentValue(FTS_USD);
        emit log_named_uint("requiredSignatures", n);
        emit log_named_uint("patched: honest FTS-USD", value);
        assertEq(value, 45_000_000_000_000_000);
        assertEq(stamp, ts);
        assertEq(IChainP(CHAIN).getLatestBlockId(), blockBefore + 1, "new Umbrella block minted");
    }

    /// One unstaked signer among requiredSignatures no longer fills the quorum.
    function test_patched_unstakedSignerDoesNotCount() public {
        _applyPatch();
        uint256 n = IChainP(CHAIN).requiredSignatures();
        (address[] memory addrs, uint256[] memory pks) = _signers(n);
        address bank = IChainP(CHAIN).stakingBank();
        for (uint256 i = 1; i < n; i++) {
            deal(bank, addrs[i], 1_000 ether); // addrs[0] stays unstaked
        }
        vm.expectRevert(bytes("not enough signatures"));
        _submit(pks, 4e34);
    }
}
