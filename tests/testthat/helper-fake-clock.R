# A fake clock for the timing paths of the decorators.
#
# install_fake_clock() binds fake Sys.time() and Sys.sleep() in the closure
# environment of one decorated function. The wrapper calls them unqualified,
# so it finds the fakes before base. local_mocked_bindings() cannot do this
# without rebinding them in the base namespace, which would reach testthat
# and every other caller too.
#
# proc.time() cannot be faked this way: it is a primitive, and the byte
# compiler inlines it, so compiled code never looks it up.
#
# The clock starts at `start` seconds and only moves when the code under test
# calls Sys.sleep() or the test calls clock$advance(). clock$sleeps records
# every requested sleep in order.
install_fake_clock <- function(decorated, start = 1000) {
  clock <- new.env(parent = emptyenv())
  clock$now <- start
  clock$sleeps <- numeric(0)
  clock$advance <- function(secs) clock$now <- clock$now + secs
  fakes <- list(
    Sys.time = function() .POSIXct(clock$now),
    Sys.sleep = function(time) {
      clock$sleeps <- c(clock$sleeps, time)
      clock$advance(time)
      invisible(NULL)
    }
  )
  list2env(fakes, envir = environment(decorated))
  clock
}
