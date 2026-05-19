use starknet::get_caller_address;
use starknet::ContractAddress;

#[starknet::interface]
pub trait Ivoter<T> {
 fn create_proposal(ref self: T, description: ByteArray, deadline: u64) -> u128;
    fn get_proposal(self: @T, proposal_id: u128) -> Proposal;
    fn get_proposal_count(self: @T) -> u128;
    
    // Voting
    fn vote(ref self: T, proposal_id: u128, choice: VoteChoice) -> bool;
    fn get_vote(self: @T, proposal_id: u128, voter: ContractAddress) -> Option<VoteReceipt>;
    fn change_vote(ref self: T, proposal_id: u128, new_choice: VoteChoice) -> bool;
    
    // Results
    fn get_vote_count(self: @T, proposal_id: u128, choice: VoteChoice) -> u128;
    fn get_winning_choice(self: @T, proposal_id: u128) -> Option<VoteChoice>;
    fn has_voted(self: @T, proposal_id: u128, voter: ContractAddress) -> bool;
    
    // Voting power (if using token-weighted voting)
    fn get_voting_power(self: @T, voter: ContractAddress, proposal_id: u128) -> u256;
}

#[derive(Copy, Drop, Serde, starknet::Store)]
pub enum VoteChoice {
    For,
    Against,
    Abstain,
}

#[derive( Drop, Serde, starknet::Store)]
pub struct Proposal {
    pub id: u128,
    pub description: ByteArray,
    pub deadline: u64,
    pub is_active: bool,
    pub total_votes: u256,
    pub is_executed: bool,
}

#[derive(Copy, Drop, Serde, starknet::Store)]
pub struct VoteReceipt {
    pub voter: ContractAddress,
    pub proposal_id: u128,
    pub choice: VoteChoice,
    //pub voting_power: u256,
    pub timestamp: u64,
    pub voted:bool
}

#[starknet::contract]

pub mod VotingContract {
    use starknet::storage::StoragePathEntry;
use starknet::{get_caller_address, get_block_timestamp};
use core::starknet::storage::{StoragePointerReadAccess, StoragePointerWriteAccess, StorageMapReadAccess, StorageMapWriteAccess, Map};
    use core::starknet::ContractAddress;
    use core::num::traits::Zero;
    use super::{VoteChoice, Proposal, VoteReceipt};

     #[storage]
     struct Storage {
        Proposals: LegacyMap::<u128, Proposal>,
        next_proposal_id: u128,
        proposal_count: u128,
        votes: LegacyMap::<(u128, ContractAddress), VoteReceipt>,
        vote_counts: Map<u128, u256>,
        token_balances: LegacyMap::<ContractAddress, u256>,
        owner: ContractAddress,
     }

     #[event]
    #[derive(Drop, starknet::Event)]
    pub enum Event {
        ProposalCreated: ProposalCreated,
        VoteCast: VoteCast,
        VoteChanged: VoteChanged,
        ProposalExecuted: ProposalExecuted,
    }

    #[derive(Drop, starknet::Event)]
    struct ProposalCreated {
        #[key]
        proposal_id: u128,
        deadline: u64,
        creator: ContractAddress,
    }
    
    #[derive(Drop, starknet::Event)]
    struct VoteCast {
        #[key]
        proposal_id: u128,
        #[key]
        voter: ContractAddress,
        choice: VoteChoice,
        voting_power: u256,
    }
    
    #[derive(Drop, starknet::Event)]
    struct VoteChanged {
        #[key]
        proposal_id: u128,
        #[key]
        voter: ContractAddress,
        old_choice: VoteChoice,
        new_choice: VoteChoice,
    }
    
    #[derive(Drop, starknet::Event)]
    struct ProposalExecuted {
        #[key]
        proposal_id: u128,
        winning_choice: VoteChoice,
    }

   
    #[constructor]
    fn constructor(ref self:ContractState, initial_owner:ContractAddress) {
        self.owner.write(initial_owner);
        self.next_proposal_id.write(1);
         self.proposal_count.write(0);
    }

     #[abi(embed_v0)]
     impl IvoterImpl of super::Ivoter<ContractState>{

      fn create_proposal(ref self: ContractState, description: ByteArray, deadline: u64)-> u128 {
            let current_time = get_block_timestamp();
            
            let caller = get_caller_address();
            assert!(caller == self.owner.read(), "must be the owner")
            assert(deadline > current_time, 'Deadline must be in future');
            assert(description.len() > 0, 'Description cannot be empty');
            assert(description.len() <= 1000, 'Description too long');

             let proposal_id = self.next_proposal_id.read();

             let proposal = Proposal {
                id: proposal_id,
                description: description,
                deadline: deadline,
                is_active: true,
                total_votes: 0,
                is_executed: false,
            };

            self.Proposals.entry(proposal_id).write(proposal);
            self.next_proposal_id.write(proposal_id + 1);
            self.proposal_count.write(self.proposal_count.read() + 1);

             self.emit(ProposalCreated {
                proposal_id: proposal_id,
                deadline: deadline,
                creator: caller,
            });

            proposal_id
            }
            
        fn get_proposal(self:@ContractState, proposal_id: u128) -> Proposal{
             self.Proposals.entry(proposal_id).read()
        }

        fn get_proposal_count(self: @ContractState) -> u128{
            self.proposal_count.read()
        }
        
        fn vote(ref self: ContractState, proposal_id: u128, choice: VoteChoice) -> bool {
            let caller = get_caller_address();
            let current_time = get_block_timestamp();

            let mut proposal = self.Proposals.entry(proposal_id).read();
             assert(proposal.id == proposal_id, 'Proposal does not exist');
             assert(proposal.is_active == true, 'Proposal not active');
             assert(proposal.is_executed == false, 'Proposal already executed');
             assert(current_time <= proposal.deadline, 'Voting period ended');

              let existing_vote = self.votes.entry((proposal_id, caller)).read();
                assert(existing_vote.voted == false, 'voted already');

                /// voting_power
            let vote_receipt = VoteReceipt {
                voter: caller,
                proposal_id: proposal_id,
                choice: choice,
                timestamp: current_time,
                voted:true
            };

             self.votes.entry((proposal_id, caller)).write(vote_receipt);

             let current_count = self.vote_counts.entry(proposal_id).read();

             self.vote_counts.entry(proposal_id).write(current_count + 1);

               self.emit(VoteCast {
                proposal_id: proposal_id,
                voter: caller,
                choice: choice,
                voting_power: current_count + 1,
            });

            true
        }
        
            fn change_vote(ref self: ContractState, proposal_id: u128, new_choice: VoteChoice) -> bool {
            let caller = get_caller_address();
            let current_time = get_block_timestamp();
            
            let proposal = self.Proposals.entry(proposal_id).read();
            assert(proposal.id == proposal_id, 'Proposal does not exist');
            assert(proposal.is_active == true, 'Proposal not active');
            assert(current_time <= proposal.deadline, 'Voting period ended');

             let existing_vote = self.votes.entry((proposal_id, caller)).read();
             assert(existing_vote.choice != new_choice, 'Same choice');

              let old_count = self.vote_counts.entry(proposal_id).read();

              self.vote_counts
                .entry(proposal_id)
                .write(old_count - 1);

            let mut updated_vote = existing_vote;
            updated_vote.choice = new_choice;
            updated_vote.timestamp = current_time;
            self.votes.entry((proposal_id, caller)).write(updated_vote);

              self.emit(VoteChanged {
                proposal_id: proposal_id,
                voter: caller,
                old_choice: existing_vote.choice,
                new_choice: new_choice,
            });
            
            true
                
            }

            
          
     }

  

}