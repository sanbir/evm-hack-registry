// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {MyCoinMasterAttack} from "./MyCoinMaster_exp.sol";

// Patch verification for the MyCoinMaster buyBYAdmin() access-control bug (Aug 2025).
//
// The fix (patch/fix.diff): buyBYAdmin() starts with require(msg.sender == admin, "s"),
// the check MyCoinMaster's later implementation (MycoinmasterV16) added in the same place.
// The patched runtime in patch/runtime/<address>.hex is the patched MycoinmasterV7 source
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode. The Mycoinmaster proxy delegatecalls into that implementation.
//
// Run offline: _shared/run_poc.sh 2025-08-MyCoinMaster_exp --match-path test/MyCoinMaster_patch.sol -vv

interface IMycoinmaster {
    function admin() external view returns (address);
    function buyBYAdmin(uint256 tokens, address sponsor, address user) external payable;
    function getLockHistory(address user) external view returns (LockEntry[] memory);
}

struct LockEntry {
    uint256 token;
    uint256 withdrawn;
    uint256 start;
    uint256 checkPoint;
    uint256 lastWithdraw;
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

contract MyCoinMasterPatchTest is Test {
    IMycoinmaster constant PROXY = IMycoinmaster(0xEF9A10D6abFd5D3aA345a008c0F9132Ce4b23E70);
    address constant IMPL = 0x5b06288303Fa4cdf99e53B25E0C880d360160536; // MycoinmasterV7
    IERC20Min constant MYC = IERC20Min(0x0f1c6638561F29F489E24D234014F4dEba1A9ABd);
    IERC20Min constant USDT = IERC20Min(0x55d398326f99059fF775485246999027B3197955);
    string constant PATCHED_RUNTIME = "patch/runtime/0x5b06288303fa4cdf99e53b25e0c880d360160536.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 56_555_696);
        vm.label(address(PROXY), "Mycoinmaster Proxy");
        vm.label(IMPL, "MycoinmasterV7");
        vm.label(address(MYC), "MYC");
        vm.label(address(USDT), "USDT");
    }

    /// The fork state already has code at this test contract's first CREATE address (the
    /// original PoC's setUp() hits CreateCollision there), so deploy the PoC's attack
    /// contract with CREATE2 and a fixed salt.
    function _deployAttack() internal returns (MyCoinMasterAttack) {
        return new MyCoinMasterAttack{salt: keccak256("MyCoinMaster patch test")}();
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original implementation anyone mints free MYC and swaps it for the pool's USDT.
    function test_vulnerable_exploitDrainsPool() public {
        uint256 poolBefore = USDT.balanceOf(address(PROXY));
        MyCoinMasterAttack exploit = _deployAttack();
        exploit.run();
        uint256 profit = USDT.balanceOf(address(exploit));
        emit log_named_decimal_uint("vulnerable: pool USDT before", poolBefore, 18);
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pool USDT after", USDT.balanceOf(address(PROXY)), 18);
        assertEq(profit, 653_629_999_995_700_000_000, "vulnerable pool pays ~653.63 USDT");
        assertEq(poolBefore - USDT.balanceOf(address(PROXY)), profit, "pool loses what the attacker gains");
    }

    /// Patched: the same attack reverts at the admin check; no MYC is minted and the pool keeps its USDT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBefore = USDT.balanceOf(address(PROXY));
        uint256 proxyMycBefore = MYC.balanceOf(address(PROXY));
        MyCoinMasterAttack exploit = _deployAttack();

        vm.expectRevert(bytes("s"));
        exploit.run();

        emit log_named_decimal_uint("patched: pool USDT before", poolBefore, 18);
        emit log_named_decimal_uint("patched: pool USDT after", USDT.balanceOf(address(PROXY)), 18);
        emit log_named_decimal_uint("patched: attacker USDT", USDT.balanceOf(address(exploit)), 18);
        assertEq(USDT.balanceOf(address(exploit)), 0, "attacker gets no USDT");
        assertEq(MYC.balanceOf(address(exploit)), 0, "attacker gets no free MYC");
        assertEq(USDT.balanceOf(address(PROXY)), poolBefore, "pool keeps its USDT");
        assertEq(MYC.balanceOf(address(PROXY)), proxyMycBefore, "no locked MYC minted");
    }

    /// The patch keeps the admin credit path working: the admin can still credit a user a
    /// locked position plus the 1% airdrop, and a non-admin still cannot.
    function test_patched_adminCanStillCreditUser() public {
        _applyPatch();
        address admin = PROXY.admin();
        address user = makeAddr("user");
        uint256 tokens = 100_000_000_000_000; // 1e14 MYC units, the same size the attack used

        vm.prank(makeAddr("stranger"));
        vm.expectRevert(bytes("s"));
        PROXY.buyBYAdmin(tokens, admin, user);

        uint256 proxyMycBefore = MYC.balanceOf(address(PROXY));
        vm.prank(admin);
        PROXY.buyBYAdmin(tokens, admin, user);

        LockEntry[] memory locks = PROXY.getLockHistory(user);
        assertEq(locks.length, 1, "one locked position");
        assertEq(locks[0].token, tokens, "locked amount recorded");
        assertEq(MYC.balanceOf(user), tokens / 100, "user receives the 1% airdrop");
        assertEq(MYC.balanceOf(address(PROXY)), proxyMycBefore + tokens, "locked MYC minted to the contract");
        emit log_named_decimal_uint("patched: admin-credited airdrop (MYC)", MYC.balanceOf(user), 9);
    }
}
