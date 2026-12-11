// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {
    IMokeLPDividend,
    MokeLPDividendExploit,
    ATTACKER,
    MOKE_DIVIDEND,
    MOKE_LP,
    DIVIDEND_POT_BNB
} from "./MOKE_exp.sol";

// Patch verification for the MOKE LP dividend drain (Aug 2026).
//
// The fix (patch/fix.diff): MokeLPDividend pays dividends only on LP deposited into it
// (depositLP / withdrawLP, userStakedLP, totalStakedLP). _syncUserLP accrues on the
// deposited amount instead of a record copied from lpToken.balanceOf, and
// distributeDividend divides by the deposited total instead of lpToken.totalSupply().
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-08-MOKE_exp --match-path test/MOKE_patch.sol -vv

interface IMokeLPDividendPatched is IMokeLPDividend {
    function depositLP(uint256 amount) external;
    function withdrawLP(uint256 amount) external;
    function userStakedLP(address user) external view returns (uint256);
    function totalStakedLP() external view returns (uint256);
}

interface ILP {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

contract MokePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x5ae569d8a0539a6a603e96a26ac8caea7ceba377.hex";
    IMokeLPDividendPatched constant DIV = IMokeLPDividendPatched(MOKE_DIVIDEND);
    ILP constant LP = ILP(MOKE_LP);

    address[] private claimers;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 113_652_608);
        vm.label(MOKE_DIVIDEND, "MokeLPDividend");
        vm.label(MOKE_LP, "MOKE/WBNB LP");
        vm.label(ATTACKER, "Attacker EOA");
        _loadClaimers();
    }

    function _applyPatch() internal {
        vm.etch(MOKE_DIVIDEND, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function claimAs(address who) external {
        vm.prank(who);
        DIV.claimDividend();
    }

    /// The attack from test/MOKE_exp.sol: seed the pot, distribute, claim with every stale clone,
    /// forward the BNB, then claim from the attacker EOA.
    function _attack() internal returns (uint256 claimed, uint256 profit) {
        uint256 attackerBefore = ATTACKER.balance;
        MokeLPDividendExploit exploit = new MokeLPDividendExploit(ATTACKER);
        vm.deal(address(exploit), DIVIDEND_POT_BNB + 1 ether);
        vm.prank(ATTACKER);
        exploit.seedAndDistribute(DIVIDEND_POT_BNB);

        for (uint256 i = 0; i < claimers.length; i++) {
            address c = claimers[i];
            uint256 before = c.balance;
            try this.claimAs(c) {
                uint256 got = c.balance - before;
                if (got > 0) {
                    vm.prank(c);
                    (bool sent,) = payable(ATTACKER).call{value: got}("");
                    require(sent, "forward failed");
                    claimed += got;
                }
            } catch {
                if (address(DIV).balance < 0.001 ether) break;
            }
        }
        try this.claimAs(ATTACKER) {} catch {}
        profit = ATTACKER.balance - attackerBefore;
    }

    /// Control: on the original code the stale clones drain the pot.
    function test_vulnerable_staleClonesDrainPot() public {
        assertEq(DIV.userLPRecord(claimers[0]), LP.balanceOf(ATTACKER), "clone #0 carries the attacker's LP record");
        assertEq(LP.balanceOf(claimers[0]), 0, "clone #0 holds no LP");
        (uint256 claimed, uint256 profit) = _attack();
        emit log_named_decimal_uint("vulnerable: claimed via clones (BNB)", claimed, 18);
        emit log_named_decimal_uint("vulnerable: attacker profit (BNB)", profit, 18);
        emit log_named_decimal_uint("vulnerable: dividend contract left (BNB)", address(DIV).balance, 18);
        assertGt(profit, 1_500 ether, "pot drained");
        assertLt(address(DIV).balance, 1 ether, "dividend contract nearly empty");
    }

    /// Patched: the same attack gets nothing; the pot stays in the contract.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 divBefore = address(DIV).balance;
        uint256 unprocessedBefore = DIV.unprocessedBNB();

        // The clone still carries the stale record, but it no longer counts.
        assertEq(DIV.userLPRecord(claimers[0]), LP.balanceOf(ATTACKER));
        assertEq(DIV.userStakedLP(claimers[0]), 0);

        (uint256 claimed, uint256 profit) = _attack();
        emit log_named_decimal_uint("patched: claimed via clones (BNB)", claimed, 18);
        emit log_named_decimal_uint("patched: attacker gain, returned seed only (BNB)", profit, 18);
        emit log_named_decimal_uint("patched: dividend contract balance (BNB)", address(DIV).balance, 18);
        assertEq(DIV.totalDividendPerLP(), 0, "nothing accrues: no LP is deposited");
        assertEq(DIV.unprocessedBNB(), unprocessedBefore + DIVIDEND_POT_BNB, "pot kept for depositors");
        assertEq(claimed, 0, "no clone is paid");
        assertEq(profit, 1 ether, "attacker only gets back the 1 BNB left over in the exploit contract");
        assertEq(address(DIV).balance, divBefore + DIVIDEND_POT_BNB, "the whole pot stays in the contract");

        // Every clone's claim reverts; e.g. clone #0:
        vm.prank(claimers[0]);
        vm.expectRevert("No dividend");
        DIV.claimDividend();
    }

    /// Patched: depositors are paid pro rata, withdrawing returns the LP, and LP that is merely held
    /// (or was held and moved on) earns nothing.
    function test_patched_depositorsPaidProRata() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address carol = makeAddr("carol");
        vm.startPrank(ATTACKER);
        LP.transfer(alice, 300 ether);
        LP.transfer(bob, 100 ether);
        LP.transfer(carol, 100 ether);
        vm.stopPrank();

        vm.startPrank(alice);
        LP.approve(address(DIV), 300 ether);
        DIV.depositLP(300 ether);
        vm.stopPrank();
        vm.startPrank(bob);
        LP.approve(address(DIV), 100 ether);
        DIV.depositLP(100 ether);
        vm.stopPrank();
        DIV.syncUserLP(carol); // carol only holds LP in her wallet
        assertEq(DIV.totalStakedLP(), 400 ether);

        uint256 bnbIn = DIV.unprocessedBNB() + 100 ether;
        vm.deal(address(this), 100 ether);
        DIV.distributeDividend{value: 100 ether}();
        uint256 perLP = DIV.totalDividendPerLP();
        assertGt(perLP, 0);

        uint256 a0 = alice.balance;
        uint256 b0 = bob.balance;
        vm.prank(alice);
        DIV.claimDividend();
        vm.prank(bob);
        DIV.claimDividend();
        uint256 aliceGot = alice.balance - a0;
        uint256 bobGot = bob.balance - b0;
        emit log_named_decimal_uint("alice (300 LP deposited) claimed", aliceGot, 18);
        emit log_named_decimal_uint("bob (100 LP deposited) claimed", bobGot, 18);
        assertEq(aliceGot, 300 ether * perLP / 1e18);
        assertEq(bobGot, 100 ether * perLP / 1e18);
        assertApproxEqAbs(aliceGot, 3 * bobGot, 3);
        assertLe(aliceGot + bobGot, bnbIn, "never more than was distributed");
        assertApproxEqAbs(aliceGot + bobGot, bnbIn, 1e6, "the whole distribution goes to depositors");

        vm.prank(carol);
        vm.expectRevert("No dividend");
        DIV.claimDividend();

        // Alice withdraws: LP comes back, later distributions go to bob alone.
        vm.prank(alice);
        DIV.withdrawLP(300 ether);
        assertEq(LP.balanceOf(alice), 300 ether, "LP returned");
        assertEq(DIV.totalStakedLP(), 100 ether);
        vm.deal(address(this), 10 ether);
        DIV.distributeDividend{value: 10 ether}();
        vm.prank(alice);
        vm.expectRevert("No dividend");
        DIV.claimDividend();
        uint256 b1 = bob.balance;
        vm.prank(bob);
        DIV.claimDividend();
        assertApproxEqAbs(bob.balance - b1, 10 ether, 1e6, "bob gets the whole second distribution");
    }

    function _loadClaimers() internal {
        // The 65 clones used by test/MOKE_exp.sol.
        claimers.push(0xd4a88C7A85e8136AcB4E7E1e6222a567C663A398);
        claimers.push(0xA7E20d4f581C2A963D92F2DcC4756178bf73A951);
        claimers.push(0xf1ba8Dacd6dE56d1305F476fc970Da2BD2Cbe9B8);
        claimers.push(0x76F046429297956f5F16a62BfA3d6B62F2caa607);
        claimers.push(0x10d75011Db7B05Ef7D7e7D9dfaD1dd2DC4B75d3E);
        claimers.push(0x4940e363D77AF5941d0278fB4B9AEB38287c1608);
        claimers.push(0xff2b0b60e18F3A99Ad18230A1493A50051978A4e);
        claimers.push(0x43e5dEa5f148186B81FF3266Cc852Ae8f487cFCb);
        claimers.push(0x66F5013Caa936Cd8995dC84f9D51e352965e7d32);
        claimers.push(0x1640268c40fD2fE9ba3A06F7b1b707f185072a74);
        claimers.push(0xC8e1154dd66016f8b0230AB4A2a82bac1F20A336);
        claimers.push(0xb05FED5a5cd7323930e35091f00A501134044a21);
        claimers.push(0x3593745916604c81E5a2bAD33849C3219749aDb0);
        claimers.push(0x92B6C2C8AE11d6363bB2BdBB950315dC3BfDb22F);
        claimers.push(0xFc6E5C4E548107b6D4e7B1bB98933a273d49d0e0);
        claimers.push(0xEecd9e49C06A8E7eB72e6A1B014709D65665C21D);
        claimers.push(0x9F8687a8a7F661B767d2C3EA70b2a6f24a391907);
        claimers.push(0xd34b989569aA4997E83877B95F93b2dB20ae89b7);
        claimers.push(0xb7D1Bf2598fbFf83129BbF2B5450a8630206cb59);
        claimers.push(0xb82759FafBCdd3b6a4968AcC6645FD629F9a997f);
        claimers.push(0xD0E0A5B134D8d4794f88A1D8B447490d46F1393d);
        claimers.push(0x9A29Bdcd74097126Ba39B0D0Fa518E8d9e286F83);
        claimers.push(0xd2c5c6d214599A0cb38219477D7fE31389D6e1Ef);
        claimers.push(0xfeb8907cB8F4dB64aCc4051c634fe990B823d378);
        claimers.push(0xa4Db6391B4C0478F502b0c18a7bEC6d82f6e2b82);
        claimers.push(0x80ee55911262eC5E6908707767F0f32c8998e512);
        claimers.push(0x2fC160152074c27EC5b7Ba9b85058DF0bfce2FE1);
        claimers.push(0x73DF41859c3a241B59626caAe588ef0F61d66D85);
        claimers.push(0x62FeA93D39b3cCD8d240E738695bAEe95179f4BB);
        claimers.push(0x02473be9FbA39277B58844aeCcB8525341869943);
        claimers.push(0x5B0b40F9852c306bfFEa0953F7cA2EB617ff6C77);
        claimers.push(0xE89a82D955561361c021141c30d849C063935A8f);
        claimers.push(0x013B889dCbD56aFc5FC245081B725B4fe7422a7E);
        claimers.push(0x6cdB79f4f5e8E09a4Cc230548f244DD0467e91eD);
        claimers.push(0xf45aA35652d2ba18AccFCb3737C529210e009eeE);
        claimers.push(0x0192551a93A17260Cdb0095ff9df8f658aBe16e5);
        claimers.push(0x1bD64122fcFe1a12503218CB82019b6c680D269B);
        claimers.push(0x3Cf2929B976bE530ae12898Bb30911fB9B7F9F82);
        claimers.push(0x5DA6B253a7646679DC981a76E2d56430caA9f18a);
        claimers.push(0x81003e66fb79886e4aBB41491646dE771B38D761);
        claimers.push(0xf2e12f27C56Ad8Eb6C8b464EE2Ff57D79Ff6f467);
        claimers.push(0x0313e270d84cBBa886BB56737C82F2f97ba40BF9);
        claimers.push(0xa4BF270000dADBC9471336D9fb813De9333477C7);
        claimers.push(0x2571fc590aCb077798192A567840bAE7086cc4E5);
        claimers.push(0x353e1a32cFF866F96b804Df3ed25bec9F91e3229);
        claimers.push(0xdaE4EfaCe3bCB36fb49BeB7400E5BBCE46383872);
        claimers.push(0x2Abe285FdcB738975d794A8f57EAC8Ea8470BFf0);
        claimers.push(0xfB6D00738dD1893e69eeeCd7FF76C91Ef51679a9);
        claimers.push(0x86e3034BdFe03D356f1462DBF522f6Bc154b7CB4);
        claimers.push(0xDd9e0e4Eed263eD0C88bD8986CeC47948E53660B);
        claimers.push(0x2283BA1471694894cDC20f67cd7478bEf3295c59);
        claimers.push(0x556DdF3DB0e231DDb877C746c35bfF878efb4AaA);
        claimers.push(0x959b319b3F33834a50bf58167A5df591F102dA87);
        claimers.push(0x315376d2c0BF3EDb2FC9955F7789d6158Aab1E22);
        claimers.push(0x3d4aF5D54b440aca4acBB10bA67efB903db28300);
        claimers.push(0xeB7D60E939bD74400D10D45EF32d84D7b6ce8e01);
        claimers.push(0x7C4838a74F4F88a59E86c49D2F458cAe69aAB9Dc);
        claimers.push(0x3a5B152D57cCf30191De3C3812968A39Bd88E651);
        claimers.push(0xdC8a09D04b2b45e8f571D9c9Ca64aB83d64212e9);
        claimers.push(0xc2555B5DabDbe72eb45bc56B3aBF6a248F614BF8);
        claimers.push(0x52f35505E181a4dD8174424FDfE7ccA7bD35ee9e);
        claimers.push(0xA6491094bCE4D2787E54d1d33Fa1BE31Ec88cC7d);
        claimers.push(0x871c5adC363553D8DDF88963CE37c0128D34CCe2);
        claimers.push(0x25e5013d0D071aE3a7eBcADBbD5C39f7F31Ec893);
        claimers.push(0x2210384762c6313BdF2109CBB4538169C8b10da4);
    }
}
