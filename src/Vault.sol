// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IRebaseToken} from "./interfaces/IRebaseToken.sol";

contract Vault {
    error Vault__RedeemFailed();

    IRebaseToken private immutable I_REBASE_TOKEN;

    event Deposit(address indexed user, uint256 amount);
    event Redeem(address indexed user, uint256 amount);

    constructor(IRebaseToken rebaseToken) {
        I_REBASE_TOKEN = rebaseToken;
    }

    receive() external payable {}

    function deposit() external payable {
        I_REBASE_TOKEN.mint(msg.sender, msg.value, I_REBASE_TOKEN.getInterestRate());
        emit Deposit(msg.sender, msg.value);
    }

    function redeem(uint256 amount) external {
        if (amount == type(uint256).max) amount = I_REBASE_TOKEN.balanceOf(msg.sender);
        I_REBASE_TOKEN.burn(msg.sender, amount);
        (bool ok,) = payable(msg.sender).call{value: amount}("");
        if (!ok) revert Vault__RedeemFailed();
        emit Redeem(msg.sender, amount);
    }

    function getRebaseToken() external view returns (address) {
        return address(I_REBASE_TOKEN);
    }
}
