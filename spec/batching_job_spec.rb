# frozen_string_literal: true

require "sidekiq/testing"

RSpec.describe Simplekiq::BatchingJob do
  before do
    Sidekiq::Testing.inline!
  end

  describe "batching" do
    let(:test_job) do
      Class.new do
        include Simplekiq::BatchingJob

        def perform_batching(arg)
          queue_batch(arg)
        end

        def perform_batch(arg)
          Output.call(arg)
        end
      end
    end

    it "runs batches" do
      stub_const("TestJob", test_job)
      stub_const("Output", output = double("Output", call: nil))

      test_job.new.perform("test")

      expect(output).to have_received(:call).with("test")
    end

    it "queues a job with a readable name" do
      stub_const("TestJob", test_job)
      allow(TestJob::SimplekiqBatch).to receive(:perform_async)

      test_job.new.perform("test")

      expect(TestJob::SimplekiqBatch).to have_received(:perform_async)
    end
  end

  describe "on_success" do
    let(:test_job) do
      Class.new do
        include Simplekiq::BatchingJob

        def perform_batching(things)
          things.each { |t| queue_batch(t) }
        end

        def perform_batch(arg)
        end

        def on_success(_, options)
          Output.call(options["args"].first)
        end
      end
    end

    it "runs the on_success callback even if no batches are run", sidekiq: :fake do
      stub_const("TestJob", test_job)
      stub_const("Output", output = double("Output", call: nil))
      stub_batches

      test_job.new.perform([])
      run_all_jobs_and_batches

      expect(output).to have_received(:call).with([])
    end

    it "runs the on_success callback when batches complete successfully", sidekiq: :fake do
      stub_const("TestJob", test_job)
      stub_const("Output", output = double("Output", call: nil))
      stub_batches

      test_job.new.perform(["test"])
      run_all_jobs_and_batches

      expect(output).to have_received(:call).with(["test"])
    end
  end

  describe "on_complete" do
    let(:test_job) do
      Class.new do
        include Simplekiq::BatchingJob

        def perform_batching(things)
          things.each { |t| queue_batch(t) }
        end

        def perform_batch(arg)
        end

        def on_complete(_, options)
          Output.call(options["args"].first)
        end
      end
    end

    it "runs the on_complete callback even if no batches are run", sidekiq: :fake do
      stub_const("TestJob", test_job)
      stub_const("Output", output = double("Output", call: nil))
      stub_batches

      test_job.new.perform([])
      run_all_jobs_and_batches

      expect(output).to have_received(:call).with([])
    end

    it "runs the on_complete callback when each job has been run once", sidekiq: :fake do
      stub_const("TestJob", test_job)
      stub_const("Output", output = double("Output", call: nil))
      stub_batches

      test_job.new.perform(["test"])
      run_all_jobs_and_batches

      expect(output).to have_received(:call).with(["test"])
    end
  end

  describe "on_death" do
    let(:test_job) do
      Class.new do
        include Simplekiq::BatchingJob

        def perform_batching(things)
          things.each { |t| queue_batch(t) }
        end

        def perform_batch(arg)
        end

        def on_death(_, options)
          Output.call(options["args"].first)
        end
      end
    end

    it "runs the on_death callback when a batch fails", sidekiq: :fake do
      stub_const("TestJob", test_job)
      stub_const("Output", output = double("Output", call: nil))
      stub_batches

      test_job.new.perform(["test"])
      fail_one_batch

      expect(output).to have_received(:call).with(["test"])
    end
  end

  describe "the generated batch class" do
    let(:job_superclass) do
      Class.new do
        include Sidekiq::Job

        sidekiq_options retry: 999

        def self.marker = "inherited from job superclass"
      end
    end

    let(:test_job) do
      Class.new(job_superclass) do
        include Simplekiq::BatchingJob

        def perform_batching(arg)
          queue_batch(arg)
        end

        def perform_batch(arg)
        end
      end
    end

    before do
      stub_const("TestJob", test_job)
    end

    context "by default (not opted in)" do
      it "inherits from Simplekiq::BaseBatch, not the job's superclass" do
        expect(TestJob::SimplekiqBatch.superclass).to eq(Simplekiq::BaseBatch)
        expect(TestJob::SimplekiqBatch).not_to respond_to(:marker)
      end

      it "does not pick up the superclass's sidekiq options" do
        expect(TestJob::SimplekiqBatch.sidekiq_options["retry"]).to eq(true)
      end

      it "performs batches via perform_batch" do
        stub_const("Output", output = double("Output", call: nil))
        test_job.define_method(:perform_batch) { |arg| Output.call(arg) }

        TestJob::SimplekiqBatch.new.perform("test")

        expect(output).to have_received(:call).with("test")
      end
    end

    describe ".batch_inherits_from_superclass!" do
      before { test_job.batch_inherits_from_superclass! }

      it "makes the batch class inherit from the including job's own superclass" do
        expect(TestJob::SimplekiqBatch.superclass).to eq(job_superclass)
        expect(TestJob::SimplekiqBatch.marker).to eq("inherited from job superclass")
      end

      it "picks up the superclass's sidekiq options" do
        expect(TestJob::SimplekiqBatch.sidekiq_options["retry"]).to eq(999)
      end

      it "names the batch class under the job" do
        expect(TestJob::SimplekiqBatch.name).to eq("TestJob::SimplekiqBatch")
      end

      it "still performs batches via perform_batch" do
        stub_const("Output", output = double("Output", call: nil))
        test_job.define_method(:perform_batch) { |arg| Output.call(arg) }

        TestJob::SimplekiqBatch.new.perform("test")

        expect(output).to have_received(:call).with("test")
      end

      it "is used when enqueuing batches" do
        allow(TestJob::SimplekiqBatch).to receive(:perform_async)

        test_job.new.perform("test")

        expect(TestJob::SimplekiqBatch).to have_received(:perform_async).with("test")
      end

      it "keeps batch_sidekiq_options set before opting in, taking precedence over the superclass" do
        test_job.batch_sidekiq_options(queue: "early", retry: 3)
        test_job.batch_inherits_from_superclass!

        expect(TestJob::SimplekiqBatch.sidekiq_options).to include("queue" => "early", "retry" => 3)
      end

      it "applies batch_sidekiq_options set after opting in" do
        test_job.batch_sidekiq_options(queue: "late")

        expect(TestJob::SimplekiqBatch.sidekiq_options).to include("queue" => "late", "retry" => 999)
      end

      context "when the job sets both sidekiq_options and batch_sidekiq_options" do
        let(:job_superclass) do
          Class.new do
            include Sidekiq::Job

            sidekiq_options retry: 999, queue: "app"
          end
        end

        before do
          test_job.sidekiq_options retry: 0
          test_job.batch_sidekiq_options retry: 0
        end

        it "applies each to its own class, with batch options taking precedence over the superclass" do
          expect(TestJob.sidekiq_options).to include("retry" => 0, "queue" => "app")
          expect(TestJob::SimplekiqBatch.sidekiq_options).to include("retry" => 0, "queue" => "app")
        end

        it "does not modify the superclass's options" do
          expect(job_superclass.sidekiq_options).to include("retry" => 999, "queue" => "app")
        end

        it "does not inherit later changes to the job's own sidekiq_options" do
          test_job.batch_inherits_from_superclass!
          test_job.sidekiq_options retry: 5

          expect(TestJob::SimplekiqBatch.sidekiq_options["retry"]).to eq(0)
        end
      end

      context "when the superclass gets Sidekiq::Job indirectly via a plain module" do
        let(:shared_behavior) do
          Module.new do
            include Sidekiq::Job
          end
        end

        let(:job_superclass) do
          mod = shared_behavior
          Class.new { include mod }
        end

        let(:test_job) do
          Class.new(job_superclass) do
            include Sidekiq::Job
            include Simplekiq::BatchingJob

            batch_sidekiq_options queue: "indirect"
            batch_inherits_from_superclass!

            def perform_batching(arg)
              queue_batch(arg)
            end

            def perform_batch(arg)
              Output.call(arg)
            end
          end
        end

        it "still gives the batch class Sidekiq's class methods" do
          expect(job_superclass).not_to respond_to(:perform_async)
          expect(TestJob::SimplekiqBatch).to respond_to(:perform_async)
        end

        it "applies batch_sidekiq_options" do
          expect(TestJob::SimplekiqBatch.sidekiq_options).to include("queue" => "indirect")
        end

        it "runs batches" do
          stub_const("Output", output = double("Output", call: nil))

          test_job.new.perform("test")

          expect(output).to have_received(:call).with("test")
        end
      end

      context "when the job has no explicit superclass" do
        let(:test_job) do
          Class.new do
            include Simplekiq::BatchingJob

            def perform_batching(arg)
              queue_batch(arg)
            end

            def perform_batch(arg)
            end
          end
        end

        it "falls back to Object" do
          expect(TestJob::SimplekiqBatch.superclass).to eq(Object)
        end
      end
    end
  end

  describe "batch_sidekiq_options" do
    let(:test_job) do
      Class.new do
        include Simplekiq::BatchingJob

        batch_sidekiq_options queue: "test_queue"

        def perform_batching(arg)
          queue_batch(arg)
        end

        def perform_batch(arg)
          Output.call(arg)
        end
      end
    end

    it "sets the sidekiq options for the base class" do
      stub_const("Test", test_job)

      expect(Test::SimplekiqBatch.sidekiq_options).to eq("queue" => "test_queue", "retry" => true)
    end
  end
end
