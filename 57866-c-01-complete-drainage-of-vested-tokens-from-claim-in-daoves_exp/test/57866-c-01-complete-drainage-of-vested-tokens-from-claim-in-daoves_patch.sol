// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {
    IDaosLive,
    DaoToken,
    DaosVesting,
    FakeDao,
    Exploit
} from "../patch/src/test/57866-c-01-complete-drainage-of-vested-tokens-from-claim-in-daoves.sol";

/// An honest DaosLive: it owns its token pot, locks it in the vesting contract
/// and reports each contributor's stored allocation.
contract HonestDao is IDaosLive {
    address public token;
    DaosVesting public vesting;
    mapping(address => uint256) public contribution;

    constructor(address _token, address _vesting) {
        token = _token;
        vesting = DaosVesting(_vesting);
    }

    function getContributionTokenAmount(address user) external view returns (uint256) {
        return contribution[user];
    }

    function setContribution(address user, uint256 amount) external {
        contribution[user] = amount;
    }

    function lockAll(uint256 amount) external {
        DaoToken(token).approve(address(vesting), amount);
        vesting.lock(token, amount);
    }

    function setSchedules(DaosVesting.Schedule[] calldata rows) external {
        vesting.setSchedules(rows);
    }
}

contract Finding57866PatchTest is Test {
    address constant CONTRIBUTOR = address(0xBEEF);
    address constant CONTRIBUTOR_2 = address(0xCAFE);
    address constant ATTACKER = address(0xA11CE);

    /// The PoC's own Exploit, unchanged, against the patched DaosVesting.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DaoToken token = e.token();
        address vesting = address(e.vesting());
        assertEq(token.balanceOf(vesting), 1000e18, "pot funded");

        vm.expectRevert(DaosVesting.ExceedsLocked.selector);
        e.run();

        assertEq(token.balanceOf(vesting), 1000e18, "vesting still holds the whole pot");
        assertEq(token.balanceOf(address(e)), 0, "attacker received nothing");
        assertEq(token.balanceOf(CONTRIBUTOR), 0, "contributor untouched");
        assertEq(e.vesting().totalClaimeds(address(e.fake())), 0, "nothing claimed for the fake dao");
    }

    function _honestSetup() internal returns (DaoToken token, DaosVesting vesting, HonestDao dao) {
        token = new DaoToken();
        vesting = new DaosVesting();
        dao = new HonestDao(address(token), address(vesting));
        token.mint(address(dao), 1000e18);
        dao.setContribution(CONTRIBUTOR, 250e18);
        dao.setContribution(CONTRIBUTOR_2, 750e18);

        DaosVesting.Schedule[] memory rows = new DaosVesting.Schedule[](2);
        rows[0] = DaosVesting.Schedule({date: 0, unlockPercent: 5_000});
        rows[1] = DaosVesting.Schedule({date: block.timestamp + 30 days, unlockPercent: 10_000});
        dao.setSchedules(rows);
        dao.lockAll(1000e18);
    }

    /// Honest flow: a dao locks its pot and its contributors vest exactly their allocation.
    function test_patched_lockedDaoPaysContributors() public {
        (DaoToken token, DaosVesting vesting, HonestDao dao) = _honestSetup();
        assertEq(token.balanceOf(address(vesting)), 1000e18, "pot locked");
        assertEq(vesting.lockedAmounts(address(dao)), 1000e18, "recorded for the dao");

        vesting.claim(address(dao), CONTRIBUTOR, 0);
        assertEq(token.balanceOf(CONTRIBUTOR), 125e18, "50% unlocked at index 0");

        vm.warp(block.timestamp + 30 days);
        vesting.claim(address(dao), CONTRIBUTOR, 1);
        assertEq(token.balanceOf(CONTRIBUTOR), 250e18, "full allocation after the cliff");
        vesting.claim(address(dao), CONTRIBUTOR, 1);
        assertEq(token.balanceOf(CONTRIBUTOR), 250e18, "no double claim");

        vesting.claim(address(dao), CONTRIBUTOR_2, 1);
        assertEq(token.balanceOf(CONTRIBUTOR_2), 750e18, "second contributor paid");
        assertEq(token.balanceOf(address(vesting)), 0, "pot fully distributed");
        assertEq(vesting.totalClaimeds(address(dao)), 1000e18, "accounting matches");
    }

    /// The finding's attack against a pot a real dao locked: a fake dao naming the
    /// same token, reporting the whole pot and arming a 100% schedule gets nothing,
    /// even after locking 1 wei of its own.
    function test_patched_fakeDaoCannotTakeAnotherDaosPot() public {
        (DaoToken token, DaosVesting vesting, HonestDao dao) = _honestSetup();
        FakeDao fake = new FakeDao(address(token), address(vesting));
        fake.arm();
        assertEq(fake.getContributionTokenAmount(ATTACKER), 1000e18, "fake reports the whole pot");

        vm.prank(ATTACKER);
        vm.expectRevert(DaosVesting.ExceedsLocked.selector);
        vesting.claim(address(fake), ATTACKER, 0);

        token.mint(address(fake), 1);
        vm.startPrank(address(fake));
        token.approve(address(vesting), 1);
        vesting.lock(address(token), 1);
        vm.stopPrank();

        vm.prank(ATTACKER);
        vm.expectRevert(DaosVesting.ExceedsLocked.selector);
        vesting.claim(address(fake), ATTACKER, 0);

        assertEq(token.balanceOf(ATTACKER), 0, "attacker received nothing");
        assertEq(token.balanceOf(address(vesting)), 1000e18 + 1, "real pot intact");

        vesting.claim(address(dao), CONTRIBUTOR, 0);
        assertEq(token.balanceOf(CONTRIBUTOR), 125e18, "real contributor still vests");
    }
}
