# frozen_string_literal: true

# This module enables you to break up your work into batches and run those
# batches as background jobs while keeping all your code in the same file.
# Including this module *implements perform* you should not override it.
# It expects you to implement two methods: #perform_batching and
# #perform_batch.
#
# Optionally you may also implement any combination of Sidekiq::Batch
# callbacks.
#   - #on_complete
#   - #on_success
#   - #on_death
#
# #perform_batching should contain your code for breaking up your work into
# smaller jobs. It handles all the Sidekiq::Batch boilerplate for you. Where
# you would normally call ExampleBatchJob.perform_async you should use
# #queue_batch. If you'd like to customize the sidekiq batch object, you can
# access it in perform_batching through the `sidekiq_batch` method.
#
# #perform_batch should contain the code that would be in your batch job. Under
# the hood, #queue_batch queues a job which will run #perform_batch.
#
# [Sidekiq::Batch documentation](https://github.com/mperham/sidekiq/wiki/Batches)
# explains batches, their lifecycle, callbacks, etc.
#
# class ExampleJob
#   include Simplekiq::BatchingJob
#
#   def perform_batching(some_id)
#     sidekiq_batch.description = "My custom batch description" # optional
#
#     Record.find(some_id).other_records.in_batches do |other_records|
#       queue_batch(other_records.ids)
#     end
#   end
#
#   def perform_batch(other_record_ids)
#     OtherRecord.where(id: other_record_ids).do_work
#   end
#
#   def on_death(_status, options)
#     same_id_as_before = options["args"].first
#     Record.find(same_id_as_before).death!
#   end

#   def on_complete(_status, options)
#     same_id_as_before = options["args"].first
#     Record.find(same_id_as_before).complete!
#   end

#   def on_success(_status, options)
#     same_id_as_before = options["args"].first
#     Record.find(same_id_as_before).success!
#   end
# end
#
# ExampleJob.perform_async(some_id)
#
# Come home to the impossible flavor of batch creation

module Simplekiq
  module BatchingJob
    include Sidekiq::Job

    BATCH_CLASS_NAME = "SimplekiqBatch"

    class << self
      def included(klass)
        klass.const_set(BATCH_CLASS_NAME, Class.new(BaseBatch))

        klass.extend ClassMethods
      end
    end

    module ClassMethods
      def batch_sidekiq_options(options)
        (@simplekiq_batch_sidekiq_options ||= {}).merge!(options)

        batch_class = const_get(BATCH_CLASS_NAME)
        batch_class.instance_eval do
          sidekiq_options(options)
        end
      end

      # Opt in to having the generated batch class (<Job>::SimplekiqBatch)
      # inherit from this job's own superclass (e.g. ApplicationJob) instead of
      # Simplekiq::BaseBatch. The batch class then picks up whatever the
      # superclass provides: sidekiq_options defaults, logging hooks, etc.
      #
      # Without calling this, the batch class keeps inheriting from
      # Simplekiq::BaseBatch and only gets Sidekiq's global default options.
      #
      # May be called before or after batch_sidekiq_options; options already set
      # through batch_sidekiq_options are re-applied and take precedence over the
      # superclass's options.
      def batch_inherits_from_superclass!
        explicit_options = @simplekiq_batch_sidekiq_options
        batch_job_class = Class.new(superclass) do
          # Re-including Sidekiq::Job in a subclass resets the inherited
          # sidekiq_options, so only include it if the superclass lacks
          # Sidekiq's class methods. Checking ancestry isn't enough: when
          # Sidekiq::Job is included via a plain module, the superclass has it
          # as an ancestor but never received the class methods.
          include Sidekiq::Job unless superclass.respond_to?(:sidekiq_options)
          include BatchPerform
        end
        batch_job_class.sidekiq_options(explicit_options) if explicit_options && !explicit_options.empty?

        send(:remove_const, BATCH_CLASS_NAME)
        const_set(BATCH_CLASS_NAME, batch_job_class)
      end
    end

    def perform(*args)
      self.batches = []

      perform_batching(*args)

      # If we're part of an existing sidekiq batch make this a child batch
      # This is necessary for it to work with orchestration; we could add an option
      # to toggle the behavior on and off.
      if batch
        batch.jobs do
          flush_batches(args)
        end
      else
        flush_batches(args)
      end
    end

    protected # TODO: should this be private?

    attr_accessor :batches

    def flush_batches(args)
      batch_job_class = self.class.const_get(BATCH_CLASS_NAME)
      sidekiq_batch.description ||= "Simplekiq Batch Jobs for #{self.class.name}, args: #{args}"

      Simplekiq.auto_define_callbacks(sidekiq_batch, args: args, job: self)

      sidekiq_batch.jobs do
        batches.each do |job_args|
          batch_job_class.perform_async(*job_args)
        end
      end
    end

    def queue_batch(*args)
      batches << args
    end

    def batch_description=(description)
      sidekiq_batch.description = description
    end

    private

    def sidekiq_batch
      @sidekiq_batch ||= Sidekiq::Batch.new
    end
  end

  module BatchPerform
    def perform(*args)
      module_parent_of_class.new.perform_batch(*args)
    end

    private

    def module_parent_of_class
      # Borrowed from https://apidock.com/rails/Module/module_parent_name
      parent_name = (self.class.name =~ /::[^:]+\Z/) ? $`.freeze : nil
      parent_name ? Object.const_get(parent_name) : Object
    end
  end

  class BaseBatch
    include Sidekiq::Job
    include BatchPerform
  end
end
