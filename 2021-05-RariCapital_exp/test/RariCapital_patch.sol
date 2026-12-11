// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Rari Capital ETH pool exploit (May 8, 2021).
//
// The fix (patch/fix.diff): Alpha Homora v1's ibETH Bank sets an `inWork` flag around
// the goblin call inside work(), and totalETH() requires the flag to be clear. Rari's
// ETH pool values its ibETH through Bank.totalETH(); read from inside work() that value
// is not final (ETH sent to the Bank during the call is refunded to the caller when
// work() ends), so the read now reverts instead of returning an inflated price.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/Bank.sol) compiled with the on-chain settings (0.5.16, 200 runs); it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2021-05-RariCapital_exp --match-path test/RariCapital_patch.sol -vv

interface IBank {
    function work(uint256 id, address goblin, uint256 loan, uint256 maxReturn, bytes calldata data) external payable;
    function deposit() external payable;
    function withdraw(uint256 share) external;
    function totalETH() external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function nextPositionID() external view returns (uint256);
    function positions(uint256) external view returns (address goblin, address owner, uint256 debtShare);
    function config() external view returns (address);
}

interface IBankConfig {
    function isGoblin(address) external view returns (bool);
}

interface IRariFundManager {
    function getFundBalance() external returns (uint256);
}

interface IERC20Min {
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
}

/// A well-behaved goblin for the functionality test: it tries to read Bank.totalETH()
/// while work() is running (as an integrator would), then returns all the ETH it got.
contract HonestGoblin {
    IBank internal immutable bank;
    bool public midWorkReadReverted;
    bytes public midWorkRevertData;

    constructor(IBank _bank) {
        bank = _bank;
    }

    function work(uint256, address, uint256, bytes calldata) external payable {
        require(msg.sender == address(bank), "only bank");
        try bank.totalETH() returns (uint256) {
            midWorkReadReverted = false;
        } catch (bytes memory reason) {
            midWorkReadReverted = true;
            midWorkRevertData = reason;
        }
        (bool ok,) = address(bank).call{value: msg.value}("");
        require(ok, "return eth");
    }

    function health(uint256) external pure returns (uint256) {
        return 0;
    }
}

contract RariCapitalPatchTest is Test {
    IBank constant BANK = IBank(0x67B66C99D3Eb37Fa76Aa3Ed1ff33E8e39F0b9c7A); // Alpha Homora v1 ibETH
    address constant ATTACKER = 0xCB36b1ee0Af68Dce5578a487fF2Da81282512233; // attacker EOA
    address constant ATTACK_CONTRACT = 0x2f755e8980f0c2E81681D82CCCd1a4BD5b4D5D46; // its contract (fToken + flash-loan logic)
    address constant GOBLIN = 0x9EED7274Ea4b614ACC217e46727d377f7e6F9b24; // SushiswapGoblin
    IRariFundManager constant RARI = IRariFundManager(0xD6e194aF3d9674b62D1b30Ec676030C23961275e); // Rari ETH pool
    IERC20Min constant REPT = IERC20Min(0xCda4770d65B4211364Cb870aD6bE19E7Ef1D65f4); // Rari ETH pool token
    address constant RARI_CONTROLLER = 0xa422890cbBE5EAa8f1c88590fBab7F319D7e24B6;
    uint256 constant SEED = 1_031 ether;
    string constant PATCHED_RUNTIME = "patch/runtime/0x67b66c99d3eb37fa76aa3ed1ff33e8e39f0b9c7a.hex";

    // work() calldata from test/RariCapital_exp.sol: strat = StrategyAddTwoSidesOptimal,
    // ext = abi.encode(fToken = the attacker's contract, 0, 0).
    bytes constant WORK_DATA =
        hex"00000000000000000000000081796c4602b82054a727527cd16119807b8c7608000000000000000000000000000000000000000000000000000000000000004000000000000000000000000000000000000000000000000000000000000000600000000000000000000000002f755e8980f0c2e81681d82cccd1a4bd5b4d5d4600000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 12_394_009);
        vm.label(address(BANK), "ibETH Bank");
        vm.label(ATTACKER, "attacker EOA");
        vm.label(ATTACK_CONTRACT, "attack contract");
        vm.label(address(RARI), "RariFundManager");
        vm.label(address(REPT), "REPT");
    }

    function _applyPatch() internal {
        vm.etch(address(BANK), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The attack from test/RariCapital_exp.sol: seed the attack contract, then one Bank.work().
    function _attack(bool expectBlocked) internal {
        vm.startPrank(ATTACKER, ATTACKER);
        (bool ok,) = ATTACK_CONTRACT.call{value: SEED}(abi.encodeWithSignature("donate()"));
        require(ok, "donate failed");
        if (expectBlocked) vm.expectRevert(bytes("!safeApprove"));
        BANK.work{value: 100_000_000}(0, GOBLIN, 0, 100_000 ether, WORK_DATA);
        vm.stopPrank();
    }

    /// Control: on the original Bank the attacker round-trips 58,903 flash-loaned ETH through
    /// Rari while it has pumped Bank.totalETH(), keeps extra REPT and takes Rari's idle ETH.
    function test_vulnerable_rariPoolDrained() public {
        uint256 fundBefore = RARI.getFundBalance();
        uint256 reptSupplyBefore = REPT.totalSupply();
        uint256 attackerReptBefore = REPT.balanceOf(ATTACK_CONTRACT);
        uint256 controllerEthBefore = RARI_CONTROLLER.balance;
        uint256 eoaBefore = ATTACKER.balance;

        _attack(false);

        uint256 fundAfter = RARI.getFundBalance();
        uint256 reptSupplyAfter = REPT.totalSupply();
        uint256 reptGained = REPT.balanceOf(ATTACK_CONTRACT) - attackerReptBefore;
        emit log_named_decimal_uint("vulnerable: Rari fund balance before", fundBefore, 18);
        emit log_named_decimal_uint("vulnerable: Rari fund balance after ", fundAfter, 18);
        emit log_named_decimal_uint("vulnerable: REPT kept by attacker contract", reptGained, 18);
        emit log_named_decimal_uint("vulnerable: ETH left in attacker contract", ATTACK_CONTRACT.balance, 18);
        emit log_named_decimal_uint("vulnerable: attacker EOA delta", ATTACKER.balance - eoaBefore, 18);
        // value of one REPT for the pool's other holders (1e18-scaled)
        uint256 priceBefore = (fundBefore * 1e18) / reptSupplyBefore;
        uint256 priceAfter = (fundAfter * 1e18) / reptSupplyAfter;
        emit log_named_decimal_uint("vulnerable: ETH per REPT before", priceBefore, 18);
        emit log_named_decimal_uint("vulnerable: ETH per REPT after ", priceAfter, 18);

        assertGt(reptGained, 28 ether, "attacker keeps ~28.6 REPT it never paid for");
        assertLt(fundAfter, fundBefore, "Rari pool lost ETH");
        assertLt(priceAfter, priceBefore, "every other REPT holder lost value");
        // the withdraw leg paid out more ETH than was deposited: Rari's idle ETH (4.19) ends in the attack contract
        assertEq(RARI_CONTROLLER.balance, 0, "Rari controller's idle ETH taken");
        assertEq(ATTACK_CONTRACT.balance, controllerEthBefore, "attack contract keeps Rari's idle ETH");
        // the ETH pumped into the Bank mid-work() came back to the attacker via work()'s excess refund
        assertGt(ATTACKER.balance, eoaBefore + 32 ether, "Bank.work refunded the pumped ETH to the attacker");
    }

    /// The patched Bank: the same two calls; Rari's valuation read inside work() reverts,
    /// so the whole work() reverts and Rari keeps its NAV, its REPT supply and its idle ETH.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 fundBefore = RARI.getFundBalance();
        uint256 reptSupplyBefore = REPT.totalSupply();
        uint256 attackerReptBefore = REPT.balanceOf(ATTACK_CONTRACT);
        uint256 controllerEthBefore = RARI_CONTROLLER.balance;
        uint256 bankEthBefore = address(BANK).balance;
        uint256 eoaBefore = ATTACKER.balance;

        _attack(true);

        emit log_named_decimal_uint("patched: Rari fund balance before", fundBefore, 18);
        emit log_named_decimal_uint("patched: Rari fund balance after ", RARI.getFundBalance(), 18);
        emit log_named_decimal_uint("patched: REPT supply after", REPT.totalSupply(), 18);
        emit log_named_decimal_uint("patched: attacker EOA delta (seed sent to own contract)", eoaBefore - ATTACKER.balance, 18);
        assertEq(RARI.getFundBalance(), fundBefore, "Rari NAV unchanged");
        assertEq(REPT.totalSupply(), reptSupplyBefore, "no REPT minted or burned");
        assertEq(REPT.balanceOf(ATTACK_CONTRACT), attackerReptBefore, "attacker gained no REPT");
        assertEq(RARI_CONTROLLER.balance, controllerEthBefore, "Rari's idle ETH untouched");
        assertEq(address(BANK).balance, bankEthBefore, "Bank balance untouched");
        assertEq(ATTACKER.balance, eoaBefore - SEED, "attacker only moved its seed into its own contract");
        assertGt(BANK.totalETH(), 0, "totalETH() readable again outside work()");
    }

    /// The patch keeps ibETH usable: deposit/withdraw price shares off totalETH() as before,
    /// work() still runs a goblin and refunds excess ETH, and the flag is cleared afterwards.
    function test_patched_depositWithdrawAndWorkStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 20 ether);

        // deposit/withdraw: shares priced off totalETH(), round trip returns the deposit (minus rounding)
        uint256 supply0 = BANK.totalSupply();
        vm.prank(alice);
        BANK.deposit{value: 10 ether}(); // accrues interest first, then mints
        uint256 shares = BANK.balanceOf(alice);
        assertEq(shares, (10 ether * supply0) / (BANK.totalETH() - 10 ether), "shares priced off totalETH");
        vm.prank(alice);
        BANK.withdraw(shares);
        assertApproxEqAbs(alice.balance, 20 ether, 1, "alice gets her 10 ETH back");

        // work(): an honest goblin (registered via the config mock) gets 1 ETH and returns it
        HonestGoblin goblin = new HonestGoblin(BANK);
        vm.mockCall(BANK.config(), abi.encodeWithSelector(IBankConfig.isGoblin.selector, address(goblin)), abi.encode(true));
        uint256 id = BANK.nextPositionID();
        uint256 totalBefore = BANK.totalETH();
        vm.prank(alice, alice);
        BANK.work{value: 1 ether}(0, address(goblin), 0, type(uint256).max, "");
        (address posGoblin, address posOwner, uint256 debtShare) = BANK.positions(id);
        assertEq(posGoblin, address(goblin), "position opened");
        assertEq(posOwner, alice, "position owner");
        assertEq(debtShare, 0, "no debt");
        assertApproxEqAbs(alice.balance, 20 ether, 1, "excess ETH refunded by work()");
        assertTrue(goblin.midWorkReadReverted(), "totalETH() is not readable mid-work");
        assertEq(
            keccak256(goblin.midWorkRevertData()),
            keccak256(abi.encodeWithSignature("Error(string)", "Bank: totalETH read during work")),
            "revert reason"
        );
        assertEq(BANK.totalETH(), totalBefore, "flag cleared: totalETH readable and unchanged after work()");
    }
}
